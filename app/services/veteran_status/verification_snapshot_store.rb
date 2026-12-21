# frozen_string_literal: true

module VeteranStatus
  # Saves one OAuth-backed status, history and disability rating snapshot. Call only after
  # every network request finishes. The shared user lock prevents consent changes or another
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
                     disability_rating_result:)
      unless storable?(confirmation_result, service_history_result, disability_rating_result)
        return failed('not_storable')
      end
      unless confirmation_result.checked_at == service_history_result.checked_at &&
             confirmation_result.checked_at == disability_rating_result.checked_at &&
             confirmation_result.source == LighthouseVerificationClient::STATUS_SOURCE
        return failed('snapshot_mismatch')
      end

      outcome = ActiveRecord::Base.transaction(requires_new: true) do
        UserLock.acquire!(user)
        next failed('consent_required') unless UserConsentVeteranStatus.retrieve_granted?(user)

        checked_at = confirmation_result.checked_at
        status = VeteranStatusResult.find_by(user_id: user.id)
        history = VeteranServiceHistoryResult.find_by(user_id: user.id)
        rating = VeteranDisabilityRatingResult.find_by(user_id: user.id)
        if [status, history, rating].compact.any? { |record| record.checked_at >= checked_at }
          next failed('newer_result_kept')
        end

        status = VeteranStatusResult.record!(user:, result: confirmation_result)
        history = VeteranServiceHistoryResult.record!(user:, result: service_history_result)
        rating = VeteranDisabilityRatingResult.record!(user:, result: disability_rating_result)
        raise ActiveRecord::Rollback unless status && history && rating

        Result.new(stored: true, error_reason: nil)
      end
      outcome || failed('not_stored')
    ensure
      # A nested writer may have populated these before the outer transaction rolled back.
      user.association(:veteran_status_result).reset
      user.association(:veteran_service_history_result).reset
      user.association(:veteran_disability_rating_result).reset
    end

    def self.storable?(confirmation_result, service_history_result, disability_rating_result)
      VeteranStatusResult::STORABLE_STATUSES.include?(confirmation_result.status) &&
        VeteranServiceHistoryResult::STORABLE_STATUSES.include?(service_history_result.status) &&
        VeteranDisabilityRatingResult::STORABLE_STATUSES.include?(disability_rating_result.status)
    end

    def self.failed(reason)
      Result.new(stored: false, error_reason: reason)
    end
    private_class_method :storable?, :failed
  end
end
