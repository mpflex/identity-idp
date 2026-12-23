# frozen_string_literal: true

module VeteranStatus
  # Completes the consent round trip using one token and one timestamp for every endpoint.
  # State and current consent are checked before exchange. Requests run outside the storage
  # transaction; all requested datasets are then saved together or none is changed.
  # Disability rating is requested only when enabled. Never grants consent.
  # Every issued token is revoked on completion, including request/storage failures. Exactly
  # one outcome event is logged, without status/reason values, history, rating, code or token.
  class VerificationRetrieval
    UNEXPECTED_ERROR_REASON = 'unexpected_error'
    ERROR_REASONS = [
      'access_denied', 'authorization_error', 'missing_authorization_request',
      'authorization_request_expired', 'state_mismatch', 'missing_code',
      UNEXPECTED_ERROR_REASON,
      *OauthTokenResult::ERROR_REASONS,
      *ServiceHistoryResult::ERROR_REASONS,
      *DisabilityRatingResult::ERROR_REASONS,
      *VerificationSnapshotStore::ERROR_REASONS
    ].uniq.freeze

    Result = Data.define(
      :status, :confirmation_result, :service_history_result, :disability_rating_result,
      :stored, :error_reason
    ) do
      def success?
        status == :retrieved && stored
      end
    end

    def initialize(user:, analytics:, oauth_client: nil, verification_client: nil,
                   clock: -> { Time.zone.now })
      @user = user
      @analytics = analytics
      @oauth_client = oauth_client
      @verification_client = verification_client
      @clock = clock
    end

    def call(authorization_request:, state:, code:, error:, expired: false)
      result = begin
        @checked_at = @clock.call
        retrieve(authorization_request:, state:, code:, error:, expired:)
      rescue StandardError
        # Exceptions can carry request credentials or a response; retain neither.
        failed(UNEXPECTED_ERROR_REASON)
      end
      log(result)
      result
    end

    private

    attr_reader :user, :analytics

    def oauth_client
      @oauth_client ||= VaClientFactory.oauth_client
    end

    def verification_client
      @verification_client ||= VaClientFactory.verification_client(clock: -> { @checked_at })
    end

    def retrieve(authorization_request:, state:, code:, error:, expired:)
      return failed('authorization_request_expired') if expired
      return failed('missing_authorization_request') unless authorization_request
      return failed('state_mismatch') unless authorization_request.state_matches?(state)
      return failed('consent_required') unless UserConsentVeteranStatus.retrieve_granted?(user)
      return failed('access_denied', status: :denied) if error == 'access_denied'
      return failed('authorization_error') if error.present?
      return failed('missing_code') if code.blank?

      token = oauth_client.exchange_code(code:, authorization_request:)
      return failed(token.error_reason) unless token.success?

      fetch_and_store(token.access_token)
    end

    def fetch_and_store(access_token)
      confirmation_result = verification_client.status(access_token:)
      return failed(confirmation_result.reason) if confirmation_result.status == :error

      service_history_result = verification_client.service_history(access_token:)
      return failed(service_history_result.error_reason) if service_history_result.status == :error

      disability_rating_result = if IdentityConfig.store.va_lighthouse_disability_rating_enabled
                                   verification_client.disability_rating(access_token:)
                                 end
      if disability_rating_result&.status == :error
        return failed(disability_rating_result.error_reason)
      end

      outcome = VerificationSnapshotStore.record!(
        user:, confirmation_result:,
        service_history_result:, disability_rating_result:
      )
      return failed(outcome.error_reason) unless outcome.success?

      Result.new(
        status: :retrieved,
        confirmation_result:,
        service_history_result:,
        disability_rating_result:,
        stored: true,
        error_reason: nil,
      )
    rescue StandardError
      failed(UNEXPECTED_ERROR_REASON)
    ensure
      oauth_client.revoke(access_token:)
    end

    def failed(reason, status: :failed)
      Result.new(
        status:,
        confirmation_result: nil,
        service_history_result: nil,
        disability_rating_result: nil,
        stored: false,
        error_reason: reason,
      )
    end

    def log(result)
      outcome = case result.status
                when :retrieved then result.service_history_result.found? ? 'found' : 'not_found'
                when :denied then 'denied'
                else 'error'
                end
      analytics.veteran_status_service_history_retrieved(
        success: result.success?,
        outcome:,
        error_reason: result.error_reason,
        disability_rating_outcome: disability_rating_outcome(result),
      )
    end

    # found or not_found only. A found summary with no rating on record is still found, so the
    # event never reveals whether a veteran has a rating, let alone its value.
    def disability_rating_outcome(result)
      return unless result.status == :retrieved

      result.disability_rating_result&.status&.to_s
    end
  end
end
