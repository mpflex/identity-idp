# frozen_string_literal: true

# Records a user's consent for an STS (token exchange) actor service provider.
# Separate from the general authorization consent captured on the identities table.
class UserConsentSts < ApplicationRecord
  self.table_name = :user_consent_sts

  belongs_to :user, inverse_of: :sts_consents

  validates :user, presence: true
  validates :target_issuer, presence: true
  validates :actor_issuer, presence: true

  scope :active, -> { where(is_revoked: false) }
  scope :unexpired, -> { where(created_at: consent_expiration.ago..) }

  # Returns true when an unexpired, non-revoked consent exists for the given
  # user, target_issuer, and actor_issuer.
  def self.consent_valid?(user:, target_issuer:, actor_issuer:)
    consent = active.find_by(user:, target_issuer:, actor_issuer:)
    return false if consent.blank?

    consent.unexpired?
  end

  def unexpired?
    created_at > self.class.consent_expiration.ago
  end

  def self.consent_expiration
    IdentityConfig.store.sts_consent_expiration_in_days.days
  end
end
