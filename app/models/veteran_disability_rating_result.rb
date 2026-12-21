# frozen_string_literal: true

# The latest normalized VA combined disability rating snapshot, including an explicit
# not-found result and a found result with no rating on record. Status and rating are
# encrypted together, bound to both this user and this purpose. No raw response, individual
# ratings, dates, ICN or tokens are stored. Use .record! rather than assigning the has_one
# association, which would destroy an existing row before the replacement is saved.
class VeteranDisabilityRatingResult < ApplicationRecord
  STORABLE_STATUSES = %i[found not_found].freeze
  PADDED_LENGTH = 256
  PAYLOAD_KIND = 'disability_rating'
  INVALID_PAYLOAD_MESSAGE = 'veteran disability rating result payload invalid'
  private_constant :PAYLOAD_KIND, :INVALID_PAYLOAD_MESSAGE

  self.filter_attributes += [:encrypted_result]

  belongs_to :user, inverse_of: :veteran_disability_rating_result

  validates :user, :encrypted_result, :checked_at, presence: true
  validates :source, inclusion: { in: [VeteranStatus::DisabilityRatingResult::SOURCE] }

  # Records only storable results with active consent, under the same user lock used by
  # granting and revoking consent. Errors and equal/older checks leave the current row alone.
  # The returned row can be a newer snapshot; callers must not assume their check was saved.
  # The savepoint allows one uniqueness retry without poisoning an enclosing transaction.
  def self.record!(user:, result:)
    return nil unless STORABLE_STATUSES.include?(result.status)

    attempts = 0
    record = begin
      attempts += 1
      transaction(requires_new: true) do
        VeteranStatus::UserLock.acquire!(user)
        record_locked(user:, result:) if UserConsentVeteranStatus.retrieve_granted?(user)
      end
    rescue ActiveRecord::RecordNotUnique
      retry if attempts < 2
      raise
    end

    user.association(:veteran_disability_rating_result).target = record if record
    record
  end

  def self.record_locked(user:, result:)
    record = find_or_initialize_by(user_id: user.id)
    return record if record.persisted? && record.checked_at >= result.checked_at

    record.result = result
    record.source = result.source
    record.checked_at = result.checked_at
    record.save!
    record
  end
  private_class_method :record_locked

  # Encrypt only an already normalized, storable result, including the owner and purpose.
  def result=(value)
    raise ArgumentError, 'user_id must be set before result' if user_id.blank?
    unless value.is_a?(VeteranStatus::DisabilityRatingResult) &&
           STORABLE_STATUSES.include?(value.status)
      raise ArgumentError, 'disability rating result is not storable'
    end

    self.encrypted_result = encryptor.encrypt(
      { user_id:, kind: PAYLOAD_KIND, status: value.status, payload: value.to_payload }.to_json,
    )
  end

  # @return [VeteranStatus::DisabilityRatingResult] rehydrated using the same rules
  # @raise [Encryption::EncryptionError] invalid or cross-user/cross-purpose ciphertext
  def result
    payload = JSON.parse(encryptor.decrypt(encrypted_result))
    unless payload.is_a?(Hash) && payload['user_id'] == user_id &&
           payload['kind'] == PAYLOAD_KIND
      raise ArgumentError, INVALID_PAYLOAD_MESSAGE
    end

    VeteranStatus::DisabilityRatingResult.from_payload(
      payload['payload'], status: payload['status'], checked_at:
    )
  rescue JSON::ParserError, TypeError, ArgumentError
    # Parser errors can include plaintext; do not retain them as exception causes.
    raise Encryption::EncryptionError, INVALID_PAYLOAD_MESSAGE, cause: nil
  end

  # Uses the same profile and validity boundaries as the status and history snapshots.
  def current?(active_profile:)
    return false unless active_profile && active_profile.user_id == user_id

    verified_at = active_profile.verified_at
    return false if verified_at.blank? || checked_at.blank?

    checked_at > verified_at && checked_at > VeteranStatusResult.validity_period.ago
  end

  private

  def encryptor
    VeteranStatus::ResultEncryptor.new(padded_length: PADDED_LENGTH)
  end
end
