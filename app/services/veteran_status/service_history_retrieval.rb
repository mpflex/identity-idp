# frozen_string_literal: true

module VeteranStatus
  # Completes VA's consent flow when the user returns to the callback: checks the state,
  # handles a denial, exchanges the code, fetches and stores history, then revokes the token.
  #
  # Contract:
  # - The state is checked first, so a forged callback (including a forged denial) fails
  #   with state_mismatch before anything else is read.
  # - Active, unexpired retrieve consent is required at the callback too, so revoking while
  #   at VA stops the retrieval. This never grants consent.
  # - Unexpected exceptions become unexpected_error, so exactly one event is always logged.
  # - Once a token is issued it is always revoked, even if the fetch raises.
  # - Logs veteran_status_service_history_retrieved exactly once per call. The event never
  #   carries history data. Result carries normalized history on success, never code or token.
  # - Success means this snapshot is stored, not merely retrieved. The network request runs
  #   before the storage transaction; callers must not wrap #call in a transaction.
  class ServiceHistoryRetrieval
    UNEXPECTED_ERROR_REASON = 'unexpected_error'
    ERROR_REASONS = [
      'access_denied',
      'authorization_error',
      'missing_authorization_request',
      'authorization_request_expired',
      'state_mismatch',
      'consent_required',
      'newer_result_kept',
      'missing_code',
      UNEXPECTED_ERROR_REASON,
      *OauthTokenResult::ERROR_REASONS,
      *ServiceHistoryResult::ERROR_REASONS,
    ].uniq.freeze

    Result = Data.define(:status, :service_history_result, :stored, :error_reason) do
      # @return [Boolean] whether VA returned a result and this snapshot is stored
      def success?
        status == :retrieved && stored
      end
    end

    # @param [User] user
    # @param [Analytics] analytics
    # @param [#exchange_code, #revoke, nil] oauth_client defaults to VaClientFactory
    # @param [#fetch, nil] service_history_client defaults to VaClientFactory
    def initialize(user:, analytics:, oauth_client: nil, service_history_client: nil)
      @user = user
      @analytics = analytics
      @oauth_client = oauth_client
      @service_history_client = service_history_client
    end

    # @param [VeteranStatus::OauthAuthorizationRequest, nil] authorization_request from the session
    # @param [String, nil] state, code, error the callback parameters
    # @param [Boolean] expired whether the session held a request that had expired
    # @return [Result]
    def call(authorization_request:, state:, code:, error:, expired: false)
      result = begin
        retrieve(authorization_request:, state:, code:, error:, expired:)
      rescue StandardError
        # The exception is dropped: it can carry the code or token.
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

    def service_history_client
      @service_history_client ||= VaClientFactory.service_history_client
    end

    def retrieve(authorization_request:, state:, code:, error:, expired:)
      return failed('authorization_request_expired') if expired
      return failed('missing_authorization_request') unless authorization_request
      return failed('state_mismatch') unless authorization_request.state_matches?(state)
      return failed('consent_required') unless UserConsentVeteranStatus.retrieve_granted?(user)
      return denied if error == 'access_denied'
      return failed('authorization_error') if error.present?
      return failed('missing_code') if code.blank?

      token = oauth_client.exchange_code(code:, authorization_request:)
      return failed(token.error_reason) unless token.success?

      fetch_and_store(token.access_token)
    end

    def fetch_and_store(access_token)
      service_history_result = service_history_client.fetch(access_token:)
      if service_history_result.status == :error
        return failed(service_history_result.error_reason)
      end

      record = VeteranServiceHistoryResult.record!(user:, result: service_history_result)
      return failed('consent_required') unless record
      return failed('newer_result_kept') unless stored?(record, service_history_result)

      Result.new(status: :retrieved, service_history_result:, stored: true, error_reason: nil)
    rescue StandardError
      # The exception is dropped: it can carry the token.
      failed(UNEXPECTED_ERROR_REASON)
    ensure
      oauth_client.revoke(access_token:)
    end

    # PostgreSQL timestamps have microsecond precision. Compare the normalized content too:
    # an equal-time, different snapshot was deliberately not substituted by .record!.
    def stored?(record, result)
      return false unless record.checked_at.floor(6) == result.checked_at.floor(6)

      saved = record.result
      saved.status == result.status && saved.to_payload == result.to_payload
    end

    def denied
      Result.new(
        status: :denied,
        service_history_result: nil,
        stored: false,
        error_reason: 'access_denied',
      )
    end

    def failed(reason)
      Result.new(status: :failed, service_history_result: nil, stored: false, error_reason: reason)
    end

    def log(result)
      analytics.veteran_status_service_history_retrieved(
        success: result.success?,
        outcome: outcome(result),
        error_reason: result.error_reason,
      )
    end

    def outcome(result)
      case result.status
      when :retrieved then result.service_history_result.found? ? 'found' : 'not_found'
      when :denied then 'denied'
      else 'error'
      end
    end
  end
end
