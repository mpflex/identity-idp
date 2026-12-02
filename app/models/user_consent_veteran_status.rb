# frozen_string_literal: true

# Records a user's consent to retrieve their veteran status from the VA (retrieve) or to
# share it with a specific service provider (share). Revoked rows are kept for history.
class UserConsentVeteranStatus < ApplicationRecord
  self.table_name = :user_consent_veteran_status

  RETRIEVE = 'retrieve'
  SHARE = 'share'
  CONSENT_TYPES = [RETRIEVE, SHARE].freeze

  belongs_to :user, inverse_of: :veteran_status_consents

  validates :user, presence: true
  validates :consent_type, inclusion: { in: CONSENT_TYPES }
  validates :target_app, presence: true, if: :share?
  validates :target_app, absence: true, if: :retrieve?

  scope :active, -> { where(is_revoked: false) }
  scope :unexpired, -> { where(arel_table[:created_at].gt(consent_expiration.ago)) }
  scope :retrieve, -> { where(consent_type: RETRIEVE) }
  scope :share, -> { where(consent_type: SHARE) }

  def self.consent_expiration
    IdentityConfig.store.veteran_status_consent_expiration_in_days.days
  end

  # @param [User] user
  # @return [Boolean] whether the user has active, unexpired retrieve consent
  def self.retrieve_granted?(user)
    active.unexpired.retrieve.exists?(user_id: user.id)
  end

  # Grants retrieve consent, refreshing the timestamp of an existing active consent so a
  # previously expired consent becomes valid again. Takes VeteranStatus::UserLock so it
  # serializes with VeteranStatusResult.record! and VeteranStatus::RevokeRetrieval.
  #
  # @param [User] user
  # @return [UserConsentVeteranStatus]
  def self.grant_retrieve!(user:)
    attempts = 0
    begin
      attempts += 1
      transaction(requires_new: true) do
        VeteranStatus::UserLock.acquire!(user)
        consent = active.retrieve.find_by(user:)
        if consent
          consent.update!(created_at: Time.zone.now)
          consent
        else
          create!(user:, consent_type: RETRIEVE)
        end
      end
    rescue ActiveRecord::RecordNotUnique
      retry if attempts < 2
      raise
    end
  end

  def retrieve?
    consent_type == RETRIEVE
  end

  def share?
    consent_type == SHARE
  end

  def unexpired?
    created_at > self.class.consent_expiration.ago
  end

  def revoke!
    update!(is_revoked: true)
  end
end
