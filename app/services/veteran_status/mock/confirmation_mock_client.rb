# frozen_string_literal: true

module VeteranStatus
  module Mock
    # Stands in for VeteranStatus::LighthouseConfirmationClient. Results are chosen only by an
    # exact, case-insensitive match on the trimmed last name against the trigger constants below.
    #
    # This mock holds no real PII or VA test-user data. The default mirrors the VA sandbox (an
    # unmatched person returns 200 with PERSON_NOT_FOUND) and fails safe, so a mock left on never
    # marks anyone a veteran. It never raises, logs nothing, makes no HTTP call, ignores every
    # field except last_name and keeps no input.
    class ConfirmationMockClient
      CONFIRMED_LAST_NAME = 'VaMockConfirmed'
      PERSON_NOT_FOUND_LAST_NAME = 'VaMockPersonNotFound'
      NOT_TITLE_38_LAST_NAME = 'VaMockNotTitleThirtyEight'
      MORE_RESEARCH_LAST_NAME = 'VaMockMoreResearch'
      NOT_CONFIRMED_ERROR_LAST_NAME = 'VaMockNotConfirmedError'
      TIMEOUT_LAST_NAME = 'VaMockTimeout'
      SERVER_ERROR_LAST_NAME = 'VaMockServerError'
      RATE_LIMITED_LAST_NAME = 'VaMockRateLimited'
      CONNECTION_FAILED_LAST_NAME = 'VaMockConnectionFailed'
      UNEXPECTED_RESPONSE_LAST_NAME = 'VaMockUnexpectedResponse'

      DEFAULT_NOT_CONFIRMED_REASON = 'PERSON_NOT_FOUND'

      NOT_CONFIRMED_TRIGGERS = {
        PERSON_NOT_FOUND_LAST_NAME => 'PERSON_NOT_FOUND',
        NOT_TITLE_38_LAST_NAME => 'NOT_TITLE_38',
        MORE_RESEARCH_LAST_NAME => 'MORE_RESEARCH_REQUIRED',
        NOT_CONFIRMED_ERROR_LAST_NAME => 'ERROR',
      }.transform_keys(&:downcase).freeze

      ERROR_TRIGGERS = {
        TIMEOUT_LAST_NAME => 'timeout',
        SERVER_ERROR_LAST_NAME => 'server_error',
        RATE_LIMITED_LAST_NAME => 'rate_limited',
        CONNECTION_FAILED_LAST_NAME => 'connection_failed',
      }.transform_keys(&:downcase).freeze

      def initialize(clock: -> { Time.zone.now })
        @clock = clock
      end

      # Parameters must stay identical to LighthouseConfirmationClient#confirm.
      # Only last_name is used; the other fields exist to match the real client.
      # @return [VeteranStatus::ConfirmationResult]
      # rubocop:disable Lint/UnusedMethodArgument
      def confirm(
        first_name:,
        last_name:,
        birth_date:,
        street_address_line1:,
        city:,
        state:,
        zip_code:,
        country:,
        middle_name: nil,
        street_address_line2: nil
      )
        # rubocop:enable Lint/UnusedMethodArgument
        checked_at = @clock.call
        trigger = last_name.to_s.strip.downcase

        if trigger == CONFIRMED_LAST_NAME.downcase
          ConfirmationResult.from_response_body({ 'veteran_status' => 'confirmed' }, checked_at:)
        elsif ERROR_TRIGGERS.key?(trigger)
          ConfirmationResult.error(reason: ERROR_TRIGGERS[trigger], checked_at:)
        elsif trigger == UNEXPECTED_RESPONSE_LAST_NAME.downcase
          ConfirmationResult.from_response_body({}, checked_at:)
        else
          not_confirmed(
            NOT_CONFIRMED_TRIGGERS.fetch(trigger, DEFAULT_NOT_CONFIRMED_REASON),
            checked_at:,
          )
        end
      end

      private

      def not_confirmed(reason, checked_at:)
        ConfirmationResult.from_response_body(
          { 'veteran_status' => 'not confirmed', 'not_confirmed_reason' => reason },
          checked_at:,
        )
      end
    end
  end
end
