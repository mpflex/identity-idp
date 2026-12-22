# frozen_string_literal: true

module VeteranStatus
  # Saves one OAuth-backed snapshot of the requested datasets. Disabled rating data is
  # neither read nor written. Call only after every network request finishes.
  # The shared user lock prevents consent changes or another
  # refresh from splitting the snapshot; every model writer runs inside this transaction and
  # they roll back together.
  module VerificationSnapshotStore
    ERROR_REASONS = %w[
      not_storable snapshot_mismatch consent_required newer_result_kept not_stored
    ].freeze
    Result = Data.define(:stored, :error_reason) do
      def success?
        stored
      end
    end

    def self.record!(user:, confirmation_result:, service_history_result:,
                     disability_rating_result: nil)
      rating_requested = IdentityConfig.store.va_lighthouse_disability_rating_enabled
      results = [confirmation_result, service_history_result]
      results << disability_rating_result if rating_requested
      unless storable?(confirmation_result, service_history_result) &&
             (!rating_requested || storable_rating?(disability_rating_result))
        return failed('not_storable')
      end
      unless results.map(&:checked_at).uniq.one? &&
             confirmation_result.source == LighthouseVerificationClient::STATUS_SOURCE
        return failed('snapshot_mismatch')
      end

      outcome = ActiveRecord::Base.transaction(requires_new: true) do
        UserLock.acquire!(user)
        next failed('consent_required') unless UserConsentVeteranStatus.retrieve_granted?(user)

        checked_at = confirmation_result.checked_at
        status = VeteranStatusResult.find_by(user_id: user.id)
        history = VeteranServiceHistoryResult.find_by(user_id: user.id)
        rating = VeteranDisabilityRatingResult.find_by(user_id: user.id) if rating_requested
        if [status, history, rating].compact.any? { |record| record.checked_at >= checked_at }
          next failed('newer_result_kept')
        end

        status = VeteranStatusResult.record!(user:, result: confirmation_result)
        history = VeteranServiceHistoryResult.record!(user:, result: service_history_result)
        if rating_requested
          rating = VeteranDisabilityRatingResult.record!(user:, result: disability_rating_result)
        end
        raise ActiveRecord::Rollback unless status && history && (!rating_requested || rating)

        Result.new(stored: true, error_reason: nil)
      end
      outcome || failed('not_stored')
    ensure
      # A nested writer may have populated these before the outer transaction rolled back.
      user.association(:veteran_status_result).reset
      user.association(:veteran_service_history_result).reset
      user.association(:veteran_disability_rating_result).reset if rating_requested
    end

    def self.storable?(confirmation_result, service_history_result)
      VeteranStatusResult::STORABLE_STATUSES.include?(confirmation_result.status) &&
        VeteranServiceHistoryResult::STORABLE_STATUSES.include?(service_history_result.status)
    end

    def self.storable_rating?(result)
      result && VeteranDisabilityRatingResult::STORABLE_STATUSES.include?(result.status)
    end

    def self.failed(reason)
      Result.new(stored: false, error_reason: reason)
    end
    private_class_method :storable?, :storable_rating?, :failed
  end
end
