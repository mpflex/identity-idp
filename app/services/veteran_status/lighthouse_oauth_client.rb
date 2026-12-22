# frozen_string_literal: true

module VeteranStatus
  # The VA Lighthouse OAuth client for the Veteran Service History and Eligibility API's
  # authorization code grant (ACG). The user is sent to VA to sign in and approve sharing,
  # and VA redirects back with a code, which this client exchanges for an access token.
  #
  # - Authorization uses PKCE S256, a state and an OpenID Connect nonce
  #   (VeteranStatus::OauthAuthorizationRequest).
  # - The client authenticates to the token and revocation endpoints with HTTP Basic.
  # - The id_token is verified against VA's JWKS (RSA signing keys only): RS256 signature,
  #   issuer, audience (with azp when there are several), expiry, required claims and nonce.
  # - Every requested scope must be granted, since Okta lets users deny individual scopes.
  # - Once VA has issued an access token, any failure revokes it and it is not returned.
  # - Sharing is point-in-time: no offline_access, so no refresh token. Callers use the
  #   access token once, then #revoke it.
  #
  # Codes, verifiers, tokens and the client secret must never reach logs or results. Faraday
  # errors can hold request headers and bodies, so they are never interpolated or logged:
  # error reasons come only from VeteranStatus::HttpErrorReason.
  class LighthouseOauthClient
    SERVICE_NAME = 'va_lighthouse_oauth'
    SCOPES = %w[openid veteran_status.read service_history.read].freeze
    DISABILITY_RATING_SCOPE = 'disability_rating_summary.read'

    ID_TOKEN_ALGORITHMS = %w[RS256].freeze
    ID_TOKEN_LEEWAY_SECONDS = 60

    class NotConfiguredError < StandardError; end

    def self.scopes
      return SCOPES unless IdentityConfig.store.va_lighthouse_disability_rating_enabled

      [*SCOPES, DISABILITY_RATING_SCOPE]
    end

    def initialize(
      base_url: IdentityConfig.store.va_lighthouse_oauth_base_url,
      client_id: IdentityConfig.store.va_lighthouse_oauth_client_id,
      client_secret: IdentityConfig.store.va_lighthouse_oauth_client_secret,
      issuer: IdentityConfig.store.va_lighthouse_oauth_issuer,
      redirect_uri: IdentityConfig.store.va_lighthouse_oauth_redirect_uri,
      timeout: IdentityConfig.store.va_lighthouse_oauth_request_timeout
    )
      @base_url = base_url.to_s.delete_suffix('/')
      @client_id = client_id
      @client_secret = client_secret
      @issuer = issuer
      @redirect_uri = redirect_uri
      @timeout = timeout
      @scopes = self.class.scopes
    end

    def configured?
      [@base_url, @client_id, @client_secret, @issuer, @redirect_uri].all?(&:present?)
    end

    # Origins the consent redirect passes through: VA's authorization endpoint, then its
    # identity provider (the issuer). The page with the consent form must allow them as
    # form-action sources, since browsers check that CSP against every redirect.
    # @return [Array<String>]
    def form_action_origins
      [@base_url, @issuer].filter_map { |url| origin(url) }.uniq
    end

    # @param [VeteranStatus::OauthAuthorizationRequest] authorization_request
    # @return [String] the VA authorization URL to redirect the user to
    # @raise [NotConfiguredError]
    def authorization_url(authorization_request)
      raise NotConfiguredError unless configured?

      query = {
        client_id: @client_id,
        redirect_uri: @redirect_uri,
        response_type: 'code',
        scope: @scopes.join(' '),
        state: authorization_request.state,
        nonce: authorization_request.nonce,
        code_challenge: authorization_request.code_challenge,
        code_challenge_method: 'S256',
      }.to_query

      "#{endpoint('authorization')}?#{query}"
    end

    # @param [String] code the authorization code from the callback
    # @param [VeteranStatus::OauthAuthorizationRequest] authorization_request from the session
    # @return [VeteranStatus::OauthTokenResult]
    def exchange_code(code:, authorization_request:)
      return OauthTokenResult.error(reason: 'not_configured') unless configured?
      return OauthTokenResult.error(reason: 'bad_request') if code.blank? || !authorization_request

      body = request_token(code:, code_verifier: authorization_request.code_verifier)
      access_token, scopes = parse_token_body(body)
      return OauthTokenResult.error(reason: 'invalid_response') unless access_token

      validate_issued_token(access_token:, scopes:, body:, nonce: authorization_request.nonce)
    rescue Faraday::Error => e
      # Do not log or interpolate e: it can hold the code, verifier and client credentials.
      OauthTokenResult.error(reason: HttpErrorReason.for(e))
    end

    # Revokes an access token. Never raises.
    #
    # @param [String] access_token
    # @return [Boolean] whether VA accepted the revocation
    def revoke(access_token:)
      return false if !configured? || access_token.blank?

      faraday.post(
        endpoint('revoke'),
        { token: access_token, token_type_hint: 'access_token' },
      ) do |req|
        req.options.context = { service_name: SERVICE_NAME }
      end
      true
    rescue Faraday::Error
      false
    end

    def inspect
      "#<#{self.class.name} base_url=#{@base_url.inspect} client_id=#{@client_id.inspect}>"
    end
    alias_method :to_s, :inspect

    # Object#as_json would serialize every instance variable, including the client secret.
    def as_json(*)
      { 'base_url' => @base_url, 'client_id' => @client_id }
    end

    private

    def endpoint(name)
      "#{@base_url}/#{name}"
    end

    def origin(url)
      uri = URI.parse(url.to_s)
      return if uri.scheme.blank? || uri.host.blank?

      "#{uri.scheme}://#{uri.host}#{":#{uri.port}" if uri.port != uri.default_port}"
    rescue URI::InvalidURIError
      nil
    end

    def request_token(code:, code_verifier:)
      faraday.post(
        endpoint('token'),
        {
          grant_type: 'authorization_code',
          code:,
          redirect_uri: @redirect_uri,
          code_verifier:,
        },
      ) do |req|
        req.options.context = { service_name: SERVICE_NAME }
      end.body
    end

    # @return [Array(String, Array<String>), nil] the access token and scopes, or nil
    def parse_token_body(body)
      return nil unless body.is_a?(Hash)

      access_token = body['access_token']
      return nil unless access_token.is_a?(String) && access_token.present?
      return nil unless body['token_type'].to_s.casecmp?('bearer')

      # RFC 6749 5.1: an omitted scope means the requested scopes were granted.
      scopes = body.key?('scope') ? body['scope'].to_s.split : @scopes
      [access_token, scopes]
    end

    # VA has issued the access token, so every failure from here revokes it.
    def validate_issued_token(access_token:, scopes:, body:, nonce:)
      reason = id_token_error(body['id_token'], nonce:)
      reason ||= 'insufficient_scope' unless (@scopes - scopes).empty?
      return OauthTokenResult.success(access_token:, scopes:) unless reason

      revoke(access_token:)
      OauthTokenResult.error(reason:)
    rescue StandardError
      revoke(access_token:)
      OauthTokenResult.error(reason: 'unexpected_error')
    end

    # @return [String, nil] an OauthTokenResult error reason, or nil when the id_token is valid
    def id_token_error(id_token, nonce:)
      return 'invalid_id_token' unless id_token.is_a?(String) && id_token.present?

      jwks = fetch_jwks
      return 'jwks_unavailable' unless jwks

      payload, _header = JWT.decode(
        id_token,
        nil,
        true,
        algorithms: ID_TOKEN_ALGORITHMS,
        jwks:,
        iss: @issuer,
        verify_iss: true,
        aud: @client_id,
        verify_aud: true,
        leeway: ID_TOKEN_LEEWAY_SECONDS,
        required_claims: %w[iss sub aud exp iat nonce],
      )

      return 'invalid_id_token' unless nonce_matches?(payload['nonce'], nonce)
      return 'invalid_id_token' unless authorized_party_valid?(payload)

      nil
    rescue JWT::DecodeError, JWT::JWKError, OpenSSL::PKey::PKeyError
      'invalid_id_token'
    end

    # OIDC Core 3.1.3.7: with several audiences, azp must be this client.
    def authorized_party_valid?(payload)
      audiences = Array(payload['aud'])
      return true if audiences.size == 1 && payload['azp'].blank?

      payload['azp'] == @client_id
    end

    def nonce_matches?(actual, expected)
      actual.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(actual, expected)
    end

    # @return [Hash, nil] the JWKS, or nil when it cannot be fetched or is not a key set
    def fetch_jwks
      body = faraday(client_auth: false).get(endpoint('keys')) do |req|
        req.options.context = { service_name: SERVICE_NAME }
      end.body

      return nil unless body.is_a?(Hash) && body['keys'].is_a?(Array)

      # Only RSA signing keys can verify RS256, and other key types can make jwt raise errors
      # outside JWT::DecodeError.
      keys = body['keys'].select do |key|
        key.is_a?(Hash) && key['kty'] == 'RSA' && key.fetch('use', 'sig') == 'sig'
      end
      { keys: }
    rescue Faraday::Error
      nil
    end

    # The JWKS is public, so client credentials are sent only to the token and revoke endpoints.
    def faraday(client_auth: true)
      Faraday.new do |conn|
        conn.options.timeout = @timeout

        # Log request metrics
        conn.request :instrumentation, name: 'request_metric.faraday'

        conn.request :authorization, :basic, @client_id, @client_secret if client_auth
        conn.request :url_encoded
        conn.headers['Accept'] = 'application/json'

        # Raise an error subclassing Faraday::Error on 4xx, 5xx, and malformed responses.
        # Must come before :json so it sees the parsed response.
        conn.response :raise_error
        conn.response :json, content_type: /\bjson$/
      end
    end
  end
end
