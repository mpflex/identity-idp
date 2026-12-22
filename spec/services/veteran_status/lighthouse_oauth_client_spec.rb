require 'rails_helper'

RSpec.describe VeteranStatus::LighthouseOauthClient do
  let(:base_url) { 'https://va.example.test/oauth2/veteran-verification/v1' }
  let(:authorization_endpoint) { "#{base_url}/authorization" }
  let(:token_url) { "#{base_url}/token" }
  let(:revoke_url) { "#{base_url}/revoke" }
  let(:jwks_url) { "#{base_url}/keys" }
  let(:client_id) { 'test-va-client-id' }
  let(:client_secret) { 'test-va-client-secret' }
  let(:issuer) { 'https://va-issuer.example.test/oauth2/test' }
  let(:redirect_uri) { 'http://www.example.com/account/veteran_status/callback' }
  let(:client_options) { {} }
  let(:client) { described_class.new(**client_options) }

  let(:authorization_request) do
    VeteranStatus::OauthAuthorizationRequest.new(
      state: 'fake-state-value',
      nonce: 'fake-nonce-value',
      code_verifier: 'fake-code-verifier-value-that-is-long-enough-1234',
    )
  end
  let(:code) { 'fake-authorization-code' }
  let(:access_token) { 'fake-va-access-token' }

  let(:signing_key) { AppArtifacts.store.oidc_primary_private_key }
  let(:kid) { 'va-test-kid' }
  let(:jwks_body) { { keys: [JWT::JWK.new(signing_key.public_key, kid:).export] } }
  let(:now) { Time.zone.now.to_i }
  let(:id_token_claims) do
    {
      iss: issuer,
      aud: client_id,
      sub: 'fake-subject',
      nonce: authorization_request.nonce,
      iat: now,
      exp: now + 300,
    }
  end
  let(:id_token_headers) { { kid: } }
  let(:id_token) { JWT.encode(id_token_claims, signing_key, 'RS256', id_token_headers) }
  let(:token_body) do
    {
      access_token:,
      token_type: 'Bearer',
      expires_in: 3600,
      scope: 'openid veteran_status.read service_history.read',
      id_token:,
    }
  end

  def stub_token(status: 200, body: token_body, content_type: 'application/json')
    stub_request(:post, token_url).to_return(
      status:,
      headers: { 'Content-Type' => content_type },
      body: body.is_a?(String) ? body : body.to_json,
    )
  end

  def stub_jwks(status: 200, body: jwks_body)
    stub_request(:get, jwks_url).to_return(
      status:,
      headers: { 'Content-Type' => 'application/json' },
      body: body.to_json,
    )
  end

  def stub_revoke(status: 200)
    stub_request(:post, revoke_url).to_return(status:, body: '')
  end

  def exchange
    client.exchange_code(code:, authorization_request:)
  end

  def basic_auth_header
    "Basic #{Base64.strict_encode64("#{client_id}:#{client_secret}")}"
  end

  it_behaves_like 'a VA OAuth client' do
    before do
      stub_token
      stub_jwks
      stub_revoke
    end
  end

  describe 'default configuration' do
    it 'reads the VA OAuth settings from IdentityConfig' do
      expect(client).to be_configured
      url = URI.parse(client.authorization_url(authorization_request))
      expect("#{url.scheme}://#{url.host}#{url.path}").to eq(authorization_endpoint)
    end
  end

  describe '#configured?' do
    %i[base_url client_id client_secret issuer redirect_uri].each do |option|
      context "when #{option} is blank" do
        let(:client_options) { { option => '' } }

        it { expect(client).not_to be_configured }
      end
    end
  end

  describe '#authorization_url' do
    subject(:url) { URI.parse(client.authorization_url(authorization_request)) }

    let(:query) { Rack::Utils.parse_query(url.query) }

    it 'points to the VA authorization endpoint' do
      expect("#{url.scheme}://#{url.host}#{url.path}").to eq(authorization_endpoint)
    end

    it 'requests an authorization code with PKCE S256, state and nonce' do
      expect(query).to eq(
        'client_id' => client_id,
        'redirect_uri' => redirect_uri,
        'response_type' => 'code',
        'scope' => 'openid veteran_status.read service_history.read',
        'state' => authorization_request.state,
        'nonce' => authorization_request.nonce,
        'code_challenge' => authorization_request.code_challenge,
        'code_challenge_method' => 'S256',
      )
    end

    it 'does not request offline access, since sharing is point-in-time' do
      expect(query['scope'].split).not_to include('offline_access')
    end

    it 'never includes the code verifier or client secret' do
      expect(url.to_s).not_to include(authorization_request.code_verifier)
      expect(url.to_s).not_to include(client_secret)
    end

    it 'tolerates a trailing slash on the base URL' do
      client = described_class.new(base_url: "#{base_url}/")

      expect(client.authorization_url(authorization_request))
        .to start_with("#{authorization_endpoint}?")
    end

    context 'when disability rating is enabled' do
      before do
        allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
          .and_return(true)
      end

      it 'also requests the required disability rating scope' do
        expect(query['scope'].split).to eq(
          %w[openid veteran_status.read service_history.read disability_rating_summary.read],
        )
      end
    end

    context 'when not configured' do
      let(:client_options) { { client_id: '' } }

      it 'raises' do
        expect { url }.to raise_error(described_class::NotConfiguredError)
      end
    end
  end

  describe '#form_action_origins' do
    it 'lists the authorization and issuer origins the consent redirect passes through' do
      expect(client.form_action_origins)
        .to eq(['https://va.example.test', 'https://va-issuer.example.test'])
    end

    it 'keeps a non-default port and lists a shared origin once' do
      client = described_class.new(
        base_url: 'https://va.example.test:8443/oauth2',
        issuer: 'https://va.example.test:8443/issuer',
      )

      expect(client.form_action_origins).to eq(['https://va.example.test:8443'])
    end

    it 'skips blank or invalid URLs' do
      client = described_class.new(base_url: '', issuer: 'not a url')

      expect(client.form_action_origins).to eq([])
    end
  end

  describe '#exchange_code' do
    context 'with a valid token response and id_token' do
      before do
        stub_token
        stub_jwks
      end

      it 'posts the code, redirect URI and PKCE verifier with HTTP Basic client auth' do
        exchange

        expect(
          a_request(:post, token_url).with(
            body: {
              grant_type: 'authorization_code',
              code:,
              redirect_uri:,
              code_verifier: authorization_request.code_verifier,
            },
            headers: {
              'Authorization' => basic_auth_header,
              'Content-Type' => 'application/x-www-form-urlencoded',
              'Accept' => 'application/json',
            },
          ),
        ).to have_been_made.once
      end

      it 'never sends the client secret in the body' do
        exchange

        expect(a_request(:post, token_url).with { |req| req.body.include?(client_secret) })
          .not_to have_been_made
      end

      it 'returns the access token and granted scopes' do
        result = exchange

        expect(result).to be_success
        expect(result.access_token).to eq(access_token)
        expect(result.scopes).to eq(
          %w[openid veteran_status.read service_history.read],
        )
      end

      it 'verifies the id_token against the JWKS' do
        exchange

        expect(a_request(:get, jwks_url)).to have_been_made.once
      end

      it 'does not send client credentials to the JWKS endpoint' do
        exchange

        expect(a_request(:get, jwks_url).with { |req| req.headers.key?('Authorization') })
          .not_to have_been_made
      end

      it 'does not revoke the token' do
        stub_revoke

        exchange

        expect(a_request(:post, revoke_url)).not_to have_been_made
      end

      context 'when the token type is lowercase bearer' do
        let(:token_body) { super().merge(token_type: 'bearer') }

        it { expect(exchange).to be_success }
      end

      context 'when aud is an array including the client id and azp is the client id' do
        let(:id_token_claims) { super().merge(aud: ['other-audience', client_id], azp: client_id) }

        it { expect(exchange).to be_success }
      end

      context 'when the id_token expired within the leeway' do
        let(:id_token_claims) { super().merge(iat: now - 600, exp: now - 30) }

        it { expect(exchange).to be_success }
      end

      context 'when the response has no scope' do
        let(:token_body) { super().except(:scope) }

        it 'treats the requested scopes as granted (RFC 6749 5.1)' do
          expect(exchange.scopes).to eq(described_class::SCOPES)
        end
      end
    end

    context 'when not configured' do
      let(:client_options) { { client_secret: '' } }

      it 'returns not_configured without a request' do
        expect(exchange.error_reason).to eq('not_configured')
        expect(a_request(:any, /va\.example\.test/)).not_to have_been_made
      end
    end

    context 'when the code is blank' do
      let(:code) { '' }

      it 'returns bad_request without a request' do
        expect(exchange.error_reason).to eq('bad_request')
        expect(a_request(:any, /va\.example\.test/)).not_to have_been_made
      end
    end

    context 'when there is no authorization request, as when the session expired' do
      let(:authorization_request) { nil }

      it 'returns bad_request without a request' do
        expect(exchange.error_reason).to eq('bad_request')
        expect(a_request(:any, /va\.example\.test/)).not_to have_been_made
      end
    end

    {
      400 => 'bad_request',
      401 => 'unauthorized',
      403 => 'forbidden',
      404 => 'not_found',
      429 => 'rate_limited',
      500 => 'server_error',
    }.each do |status, reason|
      context "when the token endpoint returns #{status}" do
        before { stub_token(status:, body: { error: 'invalid_grant' }) }

        it "returns #{reason}" do
          expect(exchange.error_reason).to eq(reason)
        end
      end
    end

    context 'when the token endpoint times out' do
      before { stub_request(:post, token_url).to_timeout }

      it { expect(exchange.error_reason).to eq('timeout') }
    end

    context 'when the token response is not JSON' do
      before { stub_token(body: 'not json', content_type: 'application/json') }

      it { expect(exchange.error_reason).to eq('invalid_json') }
    end

    [
      ['is a JSON array', []],
      ['has no access token', :no_access_token],
      ['has a blank access token', :blank_access_token],
      ['has a non-bearer token type', :mac_token],
      ['has no token type', :no_token_type],
    ].each do |description, variant|
      context "when the token response #{description}" do
        let(:token_body) do
          case variant
          when :no_access_token then super().except(:access_token)
          when :blank_access_token then super().merge(access_token: '')
          when :mac_token then super().merge(token_type: 'mac')
          when :no_token_type then super().except(:token_type)
          else variant
          end
        end

        before { stub_token }

        it 'returns invalid_response' do
          expect(exchange.error_reason).to eq('invalid_response')
        end
      end
    end

    describe 'id_token validation' do
      before do
        stub_token
        stub_jwks
        stub_revoke
      end

      shared_examples 'an invalid id_token' do
        it 'returns invalid_id_token and revokes the access token' do
          result = exchange

          expect(result.error_reason).to eq('invalid_id_token')
          expect(result.access_token).to be_nil
          expect(
            a_request(:post, revoke_url).with(
              body: { token: access_token, token_type_hint: 'access_token' },
              headers: { 'Authorization' => basic_auth_header },
            ),
          ).to have_been_made.once
        end
      end

      context 'when the id_token is missing' do
        let(:token_body) { super().except(:id_token) }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the id_token is not a JWT' do
        let(:id_token) { 'not-a-jwt' }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the issuer is wrong' do
        let(:id_token_claims) { super().merge(iss: 'https://evil.example.test') }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the audience is wrong' do
        let(:id_token_claims) { super().merge(aud: 'another-client') }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the nonce is wrong' do
        let(:id_token_claims) { super().merge(nonce: 'another-nonce') }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the nonce is missing' do
        let(:id_token_claims) { super().except(:nonce) }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the id_token is expired' do
        let(:id_token_claims) { super().merge(iat: now - 3600, exp: now - 600) }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the id_token expired just beyond the leeway' do
        let(:id_token_claims) { super().merge(iat: now - 600, exp: now - 90) }

        it_behaves_like 'an invalid id_token'
      end

      %i[sub iat exp iss aud].each do |claim|
        context "when the #{claim} claim is missing" do
          let(:id_token_claims) { super().except(claim) }

          it_behaves_like 'an invalid id_token'
        end
      end

      context 'when aud is an array including the client id without azp' do
        let(:id_token_claims) { super().merge(aud: ['other-audience', client_id]) }

        it_behaves_like 'an invalid id_token'
      end

      context 'when azp is another client' do
        let(:id_token_claims) { super().merge(azp: 'another-client') }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the id_token has no kid header' do
        let(:id_token_headers) { {} }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the JWKS has a symmetric key with the matching kid' do
        let(:jwks_body) { { keys: [{ kty: 'oct', kid:, k: Base64.urlsafe_encode64('secret') }] } }
        let(:id_token) { JWT.encode(id_token_claims, 'secret', 'HS256', kid:) }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the JWKS has a malformed EC key with the matching kid' do
        let(:jwks_body) do
          { keys: [{ kty: 'EC', kid:, crv: 'P-256', x: 'AAAA', y: 'AAAA' }] }
        end

        it_behaves_like 'an invalid id_token'
      end

      context 'when the JWKS key with the matching kid is an encryption key' do
        let(:jwks_body) do
          { keys: [JWT::JWK.new(signing_key.public_key, kid:).export.merge(use: 'enc')] }
        end

        it_behaves_like 'an invalid id_token'
      end

      context 'when revoking after a bad id_token fails' do
        let(:id_token_claims) { super().merge(nonce: 'another-nonce') }

        before { stub_revoke(status: 500) }

        it 'still returns invalid_id_token without the access token' do
          result = exchange

          expect(result.error_reason).to eq('invalid_id_token')
          expect(result.access_token).to be_nil
        end
      end

      context 'when the id_token is signed by an unknown key' do
        let(:id_token) do
          JWT.encode(id_token_claims, OpenSSL::PKey::RSA.generate(2048), 'RS256', kid:)
        end

        it_behaves_like 'an invalid id_token'
      end

      context 'when the id_token kid is not in the JWKS' do
        let(:id_token_headers) { { kid: 'unknown-kid' } }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the id_token is unsigned (alg none)' do
        let(:id_token) { JWT.encode(id_token_claims, nil, 'none', kid:) }

        it_behaves_like 'an invalid id_token'
      end

      context 'when the id_token uses HS256' do
        let(:id_token) { JWT.encode(id_token_claims, client_secret, 'HS256', kid:) }

        it_behaves_like 'an invalid id_token'
      end
    end

    describe 'granted scopes' do
      before do
        stub_token
        stub_jwks
        stub_revoke
      end

      %w[veteran_status.read service_history.read openid].each do |scope|
        context "when the user did not grant #{scope}" do
          let(:token_body) do
            super().merge(scope: (described_class::SCOPES - [scope]).join(' '))
          end

          it 'returns insufficient_scope and revokes the access token' do
            result = exchange

            expect(result.error_reason).to eq('insufficient_scope')
            expect(result.access_token).to be_nil
            expect(a_request(:post, revoke_url)).to have_been_made.once
          end
        end
      end
    end

    context 'when disability rating is enabled' do
      before do
        allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
          .and_return(true)
        stub_token
        stub_jwks
        stub_revoke
      end

      it 'rejects and revokes a token that lacks the required rating scope' do
        expect(exchange.error_reason).to eq('insufficient_scope')
        expect(a_request(:post, revoke_url)).to have_been_made.once
      end

      context 'with all requested scopes granted' do
        let(:token_body) do
          super().merge(
            scope: 'openid veteran_status.read service_history.read disability_rating_summary.read',
          )
        end

        it 'accepts the token' do
          expect(exchange).to be_success
          expect(a_request(:post, revoke_url)).not_to have_been_made
        end
      end

      context 'with scope omitted' do
        let(:token_body) { super().except(:scope) }

        it 'uses all requested scopes, including rating' do
          expect(exchange.scopes).to eq(
            %w[openid veteran_status.read service_history.read disability_rating_summary.read],
          )
        end
      end
    end

    context 'when validation raises an unexpected error after the token was issued' do
      before do
        stub_token
        stub_jwks
        stub_revoke
        allow(JWT).to receive(:decode).and_raise(NoMethodError)
      end

      it 'returns unexpected_error and revokes the access token' do
        result = exchange

        expect(result.error_reason).to eq('unexpected_error')
        expect(result.access_token).to be_nil
        expect(a_request(:post, revoke_url)).to have_been_made.once
      end
    end

    context 'when the JWKS cannot be fetched' do
      before do
        stub_token
        stub_jwks(status: 503, body: {})
        stub_revoke
      end

      it 'returns jwks_unavailable and revokes the access token' do
        expect(exchange.error_reason).to eq('jwks_unavailable')
        expect(a_request(:post, revoke_url)).to have_been_made.once
      end
    end

    context 'when the JWKS response is not a key set' do
      before do
        stub_token
        stub_jwks(body: { not: 'keys' })
        stub_revoke
      end

      it { expect(exchange.error_reason).to eq('jwks_unavailable') }
    end

    it 'never puts the code, verifier, token or secret into an error result' do
      stub_token(status: 400, body: { error: 'invalid_grant', code:, access_token: })

      result = exchange

      [code, authorization_request.code_verifier, access_token, client_secret].each do |value|
        expect(result.inspect).not_to include(value)
      end
    end
  end

  describe '#revoke' do
    it 'posts the access token with HTTP Basic client auth and returns true' do
      stub_revoke

      expect(client.revoke(access_token:)).to eq(true)
      expect(
        a_request(:post, revoke_url).with(
          body: { token: access_token, token_type_hint: 'access_token' },
          headers: {
            'Authorization' => basic_auth_header,
            'Content-Type' => 'application/x-www-form-urlencoded',
          },
        ),
      ).to have_been_made.once
    end

    it 'returns false on an HTTP error' do
      stub_revoke(status: 500)

      expect(client.revoke(access_token:)).to eq(false)
    end

    it 'returns false on a timeout' do
      stub_request(:post, revoke_url).to_timeout

      expect(client.revoke(access_token:)).to eq(false)
    end

    it 'returns false without a request for a blank token' do
      expect(client.revoke(access_token: '')).to eq(false)
      expect(client.revoke(access_token: nil)).to eq(false)
      expect(a_request(:post, revoke_url)).not_to have_been_made
    end

    context 'when not configured' do
      let(:client_options) { { base_url: '' } }

      it 'returns false without a request' do
        expect(client.revoke(access_token:)).to eq(false)
        expect(a_request(:any, /va\.example\.test/)).not_to have_been_made
      end
    end
  end

  describe '#inspect and #as_json' do
    it 'never shows the client secret' do
      expect(client.inspect).not_to include(client_secret)
      expect(client.to_json).not_to include(client_secret)
    end
  end
end
