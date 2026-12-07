# frozen_string_literal: true

module VeteranStatus
  # Checks a verified user's veteran status with the VA Lighthouse Veteran Confirmation API
  # and stores a storable result.
  #
  # Contract:
  # - Callers must not wrap #call in a transaction. The VA request runs outside any
  #   transaction and before VeteranStatus::UserLock is taken (inside
  #   VeteranStatusResult.record!).
  # - pii is the active profile's decrypted session PII (Pii::Attributes).
  # - This never grants consent. The user must already have active, unexpired retrieve consent.
  # - Result#stored is true only when this check's result is what is stored. It is false for
  #   error results, and when record! keeps a newer row from a concurrent check.
  # - Unexpected client exceptions become an unexpected_error result. Exceptions from the
  #   gate checks, the PII mapping or record! are logged as an internal error and re-raised.
  #
  # Logs veteran_status_checked exactly once per call. Neither the event nor the Result
  # carries PII, and the event never carries the veteran status or a not-confirmed reason.
  class Checker
    MISSING_FIELDS_REASON = 'missing_required_fields'
    UNEXPECTED_ERROR_REASON = 'unexpected_error'

    Result = Data.define(:confirmation_result, :stored, :error) do
      # @return [Boolean] whether VA returned a result and it was stored
      def success?
        error.nil? && stored
      end
    end

    attr_reader :user, :pii, :analytics, :client, :clock

    # @param [User] user
    # @param [Pii::Attributes, nil] pii the active profile's decrypted session PII
    # @param [Analytics] analytics
    # @param [#confirm, nil] client defaults to ConfirmationClientFactory.build
    # @param [#call] clock
    def initialize(user:, pii:, analytics:, client: nil, clock: -> { Time.zone.now })
      @user = user
      @pii = pii
      @analytics = analytics
      @client = client
      @clock = clock
    end

    # @return [Result]
    def call
      error, mapped = prepare
      if error
        result = Result.new(confirmation_result: nil, stored: false, error:)
        log(result)
        return result
      end

      confirmation_result = confirm(mapped)

      record = begin
        VeteranStatusResult.record!(user:, result: confirmation_result)
      rescue StandardError
        log(
          Result.new(confirmation_result:, stored: false, error: :internal),
          missing_fields: mapped.missing_fields,
        )
        raise
      end

      stored = stored?(record, confirmation_result)
      if record.nil? && VeteranStatusResult::STORABLE_STATUSES.include?(confirmation_result.status)
        error = :consent_required
      end

      result = Result.new(confirmation_result:, stored:, error:)
      log(result, missing_fields: mapped.missing_fields)
      result
    end

    private

    # @return [Array(Symbol, nil), Array(nil, ConfirmationParams::Mapped)]
    def prepare
      error = gate_error
      return [error, nil] if error

      [nil, ConfirmationParams.from_pii(pii)]
    rescue StandardError
      log(Result.new(confirmation_result: nil, stored: false, error: :internal))
      raise
    end

    def gate_error
      return :disabled unless IdentityConfig.store.va_lighthouse_confirmation_enabled
      return :not_verified unless user.active_profile.present?
      return :consent_required unless UserConsentVeteranStatus.retrieve_granted?(user)

      nil
    end

    def confirm(mapped)
      unless mapped.complete?
        return ConfirmationResult.error(reason: MISSING_FIELDS_REASON, checked_at: clock.call)
      end

      begin
        (client || ConfirmationClientFactory.build(clock:)).confirm(**mapped.params)
      rescue StandardError
        # The exception is dropped: its message can carry PII.
        ConfirmationResult.error(reason: UNEXPECTED_ERROR_REASON, checked_at: clock.call)
      end
    end

    # The stored checked_at has microsecond precision, so compare at that precision.
    def stored?(record, confirmation_result)
      return false if record.nil?

      record.checked_at.floor(6) == confirmation_result.checked_at.floor(6)
    end

    def log(result, missing_fields: [])
      confirmation_result = result.confirmation_result
      error_result = confirmation_result&.status == :error
      outcome = if confirmation_result
                  error_result ? 'error' : 'va_result'
                end

      analytics.veteran_status_checked(
        success: result.success?,
        stored: result.stored,
        error_details: result.error && { base: { result.error => true } },
        outcome:,
        error_reason: error_result ? confirmation_result.reason : nil,
        source: confirmation_result&.source,
        missing_fields: missing_fields.map(&:to_s).presence,
      )
    end
  end
end
