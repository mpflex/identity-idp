# frozen_string_literal: true

module VeteranStatus
  # Revokes a user's consent to retrieve veteran status. Because shared status depends on
  # retrieval, this also revokes every share consent and destroys stored status, history and
  # disability rating.
  # Revoked consent rows are kept. Safe to call repeatedly.
  class RevokeRetrieval
    attr_reader :user

    def initialize(user:)
      @user = user
    end

    # @return [true]
    def call
      ActiveRecord::Base.transaction do
        # Serializes with status/history .record! and consent grants using the same lock.
        UserLock.acquire!(user)
        consents = UserConsentVeteranStatus.active.where(user_id: user.id)
        consents.retrieve.find_each(&:revoke!)
        consents.share.find_each(&:revoke!)
        VeteranStatusResult.find_by(user_id: user.id)&.destroy!
        VeteranServiceHistoryResult.find_by(user_id: user.id)&.destroy!
        VeteranDisabilityRatingResult.find_by(user_id: user.id)&.destroy!
      end

      user.association(:veteran_disability_rating_result).reset
      user.association(:veteran_service_history_result).reset
      user.association(:veteran_status_result).reset
      user.association(:veteran_status_consents).reset
      true
    end
  end
end
