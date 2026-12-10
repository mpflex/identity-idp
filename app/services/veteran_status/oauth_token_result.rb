# frozen_string_literal: true

module VeteranStatus
  # The outcome of exchanging a VA OAuth authorization code. A success carries the access
  # token, which is used once and then revoked, and must never be logged, stored or shown:
  # #inspect and #to_s redact it.
  class OauthTokenResult
    ERROR_REASONS = [
      *HttpErrorReason::REASONS,
      'not_configured',
      'invalid_response',
      'invalid_id_token',
      'jwks_unavailable',
      'insufficient_scope',
    ].uniq.freeze

    attr_reader :access_token, :scopes, :error_reason

    # @param [String] access_token
    # @param [Array<String>] scopes the scopes VA says it granted
    def self.success(access_token:, scopes:)
      raise ArgumentError, 'access_token is required' if access_token.blank?

      new(access_token:, scopes:, error_reason: nil)
    end

    # @param [String] reason one of ERROR_REASONS
    def self.error(reason:)
      raise ArgumentError, "unknown reason: #{reason}" unless ERROR_REASONS.include?(reason)

      new(access_token: nil, scopes: [], error_reason: reason)
    end

    def initialize(access_token:, scopes:, error_reason:)
      @access_token = access_token
      @scopes = Array(scopes).map(&:to_s).freeze
      @error_reason = error_reason
    end
    private_class_method :new

    def success?
      error_reason.nil?
    end

    def scope_granted?(scope)
      scopes.include?(scope)
    end

    def inspect
      token = access_token ? '[REDACTED]' : 'nil'
      "#<#{self.class.name} access_token=#{token} scopes=#{scopes.inspect} " \
        "error_reason=#{error_reason.inspect}>"
    end
    alias_method :to_s, :inspect

    # Object#as_json would serialize every instance variable, including the access token.
    def as_json(*)
      { 'success' => success?, 'scopes' => scopes, 'error_reason' => error_reason }
    end
  end
end
