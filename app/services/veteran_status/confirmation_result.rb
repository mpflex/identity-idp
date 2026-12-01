# frozen_string_literal: true

module VeteranStatus
  # Normalized outcome of a VA Lighthouse Veteran Confirmation check.
  #
  # VA says "not confirmed" does not mean "not a veteran", so only a confirmed result sets
  # is_veteran. The raw VA response is never retained.
  ConfirmationResult = Data.define(:status, :reason, :source, :checked_at)

  class ConfirmationResult
    SOURCE = 'va_lighthouse_veteran_confirmation'
    NOT_CONFIRMED_REASONS = %w[PERSON_NOT_FOUND NOT_TITLE_38 MORE_RESEARCH_REQUIRED ERROR].freeze
    UNRECOGNIZED_REASON = 'UNRECOGNIZED'
    UNEXPECTED_RESPONSE_REASON = 'unexpected_response'

    def self.from_response_body(body, checked_at:)
      veteran_status = body['veteran_status'] if body.is_a?(Hash)

      case veteran_status
      when 'confirmed'
        new(status: :confirmed, reason: nil, source: SOURCE, checked_at:)
      when 'not confirmed', 'not_confirmed'
        new(
          status: :not_confirmed,
          reason: normalize_reason(body['not_confirmed_reason']),
          source: SOURCE,
          checked_at:,
        )
      else
        error(reason: UNEXPECTED_RESPONSE_REASON, checked_at:)
      end
    end

    def self.error(reason:, checked_at:)
      new(status: :error, reason:, source: SOURCE, checked_at:)
    end

    def self.normalize_reason(reason)
      NOT_CONFIRMED_REASONS.include?(reason) ? reason : UNRECOGNIZED_REASON
    end
    private_class_method :normalize_reason

    def confirmed?
      status == :confirmed
    end

    def fields
      { is_veteran: confirmed? || nil }
    end
  end
end
