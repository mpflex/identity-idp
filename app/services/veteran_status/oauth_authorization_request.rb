# frozen_string_literal: true

module VeteranStatus
  # The per-attempt secrets for one VA OAuth authorization code flow: the state (CSRF
  # protection for the callback), the OpenID Connect nonce (binds the id_token to this
  # attempt) and the PKCE code verifier (RFC 7636). Stored in the user session between the
  # redirect to VA and the callback, and never sent anywhere else.
  class OauthAuthorizationRequest
    # Session hash keys. The state is stored as oauth_state because SessionEncryptor rejects
    # 'state', a PII address field name, anywhere in the session.
    SESSION_KEYS = { state: 'oauth_state', nonce: 'nonce', code_verifier: 'code_verifier' }.freeze

    attr_reader :state, :nonce, :code_verifier

    # @return [OauthAuthorizationRequest] with 256 bits of randomness in each value
    def self.generate
      new(
        state: SecureRandom.urlsafe_base64(32),
        nonce: SecureRandom.urlsafe_base64(32),
        code_verifier: SecureRandom.urlsafe_base64(32),
      )
    end

    # @param [Hash, nil] hash from #to_h, with string or symbol keys
    # @return [OauthAuthorizationRequest, nil] nil unless every value is a present string
    def self.from_h(hash)
      return nil unless hash.is_a?(Hash)

      values = SESSION_KEYS.transform_values { |key| hash[key] || hash[key.to_sym] }
      return nil unless values.values.all? { |value| value.is_a?(String) && value.present? }

      new(**values)
    end

    def initialize(state:, nonce:, code_verifier:)
      @state = state
      @nonce = nonce
      @code_verifier = code_verifier
    end

    # @return [String] the S256 PKCE code challenge for the verifier
    def code_challenge
      Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false)
    end

    # Constant-time comparison with the state returned on the callback.
    def state_matches?(other_state)
      other_state.is_a?(String) && other_state.present? &&
        ActiveSupport::SecurityUtils.secure_compare(state, other_state)
    end

    # @return [Hash{String => String}] for the session
    def to_h
      SESSION_KEYS.to_h { |attribute, key| [key, public_send(attribute)] }
    end

    def ==(other)
      other.is_a?(self.class) && other.to_h == to_h
    end
    alias_method :eql?, :==

    def hash
      to_h.hash
    end

    def inspect
      "#<#{self.class.name} [REDACTED]>"
    end
    alias_method :to_s, :inspect

    # Object#as_json would serialize every instance variable. Use #to_h for the session.
    def as_json(*)
      raise NotImplementedError, 'use #to_h for the session; never serialize elsewhere'
    end
  end
end
