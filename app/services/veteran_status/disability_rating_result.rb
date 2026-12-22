# frozen_string_literal: true

module VeteranStatus
  # The normalized outcome of a VA Lighthouse disability rating summary request
  # (GET /summary/disability_rating). Only the combined disability rating is kept. Effective
  # dates, individual ratings and the veteran's ICN are dropped, and the raw response is never
  # retained.
  #
  # VA answers a veteran with no rating record with a 200 whose indicators are all null, which
  # is found with no rating. A veteran VA can't identify is not_found. VA rounds combined
  # ratings to the nearest 10, so any other value is an unexpected response, never shown as
  # "no rating on record".
  class DisabilityRatingResult
    SOURCE = 'va_lighthouse_disability_rating_summary'
    STATUSES = %i[found not_found error].freeze
    UNEXPECTED_RESPONSE_REASON = 'unexpected_response'
    ERROR_REASONS = [
      *HttpErrorReason::REASONS,
      'not_configured',
      'missing_token',
      UNEXPECTED_RESPONSE_REASON,
    ].uniq.freeze
    COMBINED_RATINGS = (0..100).step(10).to_a.freeze

    attr_reader :status, :combined_rating, :error_reason, :checked_at

    # @param [Object] body the parsed JSON body of a 200 response
    # @param [ActiveSupport::TimeWithZone] checked_at
    # @return [DisabilityRatingResult] found, or an unexpected_response error
    def self.from_response_body(body, checked_at:)
      data = body['data'] if body.is_a?(Hash)
      attributes = data['attributes'] if data.is_a?(Hash)
      unless attributes.is_a?(Hash) && attributes.key?('combined_disability_rating')
        return error(reason: UNEXPECTED_RESPONSE_REASON, checked_at:)
      end

      rating = attributes['combined_disability_rating']
      unless rating.nil? || valid_rating?(rating)
        return error(reason: UNEXPECTED_RESPONSE_REASON, checked_at:)
      end

      new(status: :found, combined_rating: rating, error_reason: nil, checked_at:)
    end

    # Rehydrates a canonical normalized payload, not a raw VA response. Rejects any changed,
    # missing or extra field rather than silently repairing persisted data.
    #
    # @raise [ArgumentError] if the payload is not a canonical found or not_found result
    def self.from_payload(payload, status:, checked_at:)
      unless payload.is_a?(Hash) && payload.keys == ['combined_rating']
        raise ArgumentError, 'invalid disability rating payload'
      end

      rating = payload['combined_rating']
      case status
      when 'not_found'
        return not_found(checked_at:) if rating.nil?
      when 'found'
        if rating.nil? || valid_rating?(rating)
          return new(status: :found, combined_rating: rating, error_reason: nil, checked_at:)
        end
      end

      raise ArgumentError, 'invalid disability rating payload'
    end

    # VA could not identify the veteran.
    def self.not_found(checked_at:)
      new(status: :not_found, combined_rating: nil, error_reason: nil, checked_at:)
    end

    # @param [String] reason one of ERROR_REASONS
    def self.error(reason:, checked_at:)
      raise ArgumentError, "unknown reason: #{reason}" unless ERROR_REASONS.include?(reason)

      new(status: :error, combined_rating: nil, error_reason: reason, checked_at:)
    end

    def self.valid_rating?(rating)
      rating.is_a?(Integer) && COMBINED_RATINGS.include?(rating)
    end
    private_class_method :valid_rating?

    def initialize(status:, combined_rating:, error_reason:, checked_at:)
      @status = status
      @combined_rating = combined_rating
      @error_reason = error_reason
      @checked_at = checked_at
    end
    private_class_method :new

    def source
      SOURCE
    end

    def found?
      status == :found
    end

    # @return [Hash] the JSON-friendly payload of kept fields, for storage
    def to_payload
      { 'combined_rating' => combined_rating }
    end

    # A disability rating is sensitive; keep it out of logs and error messages.
    def inspect
      "#<#{self.class.name} status=#{status.inspect} error_reason=#{error_reason.inspect}>"
    end
    alias_method :to_s, :inspect
  end
end
