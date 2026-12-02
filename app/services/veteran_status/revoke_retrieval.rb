# frozen_string_literal: true

module VeteranStatus
  # Revokes a user's consent to retrieve veteran status. Because shared status depends on
  # retrieval, this also revokes every share consent and destroys the stored result.
  # Revoked consent rows are kept. Safe to call repeatedly.
  class RevokeRetrieval
    attr_reader :user

    def initialize(user:)
      @user = user
    end

    # @return [true]
    def call
      ActiveRecord::Base.transaction do
        # Serializes with VeteranStatusResult.record!, which takes the same lock. A fresh
        # copy is locked so the caller's user object is not reloaded.
        User.lock.find(user.id)
        consents = UserConsentVeteranStatus.active.where(user_id: user.id)
        consents.retrieve.find_each(&:revoke!)
        consents.share.find_each(&:revoke!)
        VeteranStatusResult.find_by(user_id: user.id)&.destroy!
      end

      user.association(:veteran_status_result).reset
      user.association(:veteran_status_consents).reset
      true
    end
  end
end
