# frozen_string_literal: true

# Latest storable veteran status check result for a user. Only the normalized status and
# reason are kept, encrypted at rest with VeteranStatus::ResultEncryptor. The encrypted
# payload also carries the user_id, which is verified on read so a ciphertext copied to
# another user's row does not decrypt. The raw VA response is never stored.
class VeteranStatusResult < ApplicationRecord
  STORABLE_STATUSES = %i[confirmed not_confirmed].freeze
  STORABLE_REASONS = [
    *VeteranStatus::ConfirmationResult::NOT_CONFIRMED_REASONS,
    VeteranStatus::ConfirmationResult::UNRECOGNIZED_REASON,
  ].freeze
  RESULT_KEYS = %i[status reason].freeze
  INVALID_PAYLOAD_MESSAGE = 'veteran status result payload invalid'
  private_constant :INVALID_PAYLOAD_MESSAGE

  belongs_to :user, inverse_of: :veteran_status_result

  validates :user, presence: true
  validates :encrypted_result, presence: true
  validates :source, presence: true
  validates :checked_at, presence: true
  validate :status_is_storable
  validate :reason_matches_status

  def self.validity_period
    IdentityConfig.store.veteran_status_result_validity_in_days.days
  end

  # Stores a storable ConfirmationResult as the user's latest result, updating in place.
  # This is the only write path. Nothing is stored unless the user has active, unexpired
  # retrieve consent. Error results are not stored, and a result is never replaced by one
  # checked at the same time or earlier, so in those cases any prior result is left untouched.
  #
  # Takes VeteranStatus::UserLock so that recording serializes with
  # VeteranStatus::RevokeRetrieval and UserConsentVeteranStatus.grant_retrieve!.
  #
  # @param [User] user
  # @param [VeteranStatus::ConfirmationResult] result
  # @return [VeteranStatusResult, nil] nil when nothing was stored or kept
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

    user.association(:veteran_status_result).target = record if record
    record
  end

  def self.record_locked(user:, result:)
    record = find_or_initialize_by(user_id: user.id)
    return record if record.persisted? && record.checked_at >= result.checked_at

    record.result = { status: result.status, reason: result.reason }
    record.source = result.source
    record.checked_at = result.checked_at
    record.save!
    record
  end
  private_class_method :record_locked

  # Encrypts status and reason together with user_id. user_id must already be set
  # (record! sets it before assigning).
  #
  # @param [Hash] values a hash with status and reason; other keys are dropped
  # @raise [ArgumentError] if user_id is blank
  def result=(values)
    raise ArgumentError, 'user_id must be set before result' if user_id.blank?

    slice = values.to_h.symbolize_keys.slice(*RESULT_KEYS)
    payload = { user_id:, status: slice[:status], reason: slice[:reason] }
    self.encrypted_result = encryptor.encrypt(payload.to_json)
  end

  # @return [Hash] the decrypted status (symbol) and reason
  # @raise [Encryption::EncryptionError] if the payload does not decrypt, is malformed, or
  #   belongs to another user. The message never includes the plaintext.
  def result
    return {} if encrypted_result.blank?

    decrypted = parse_payload(encryptor.decrypt(encrypted_result))
    if decrypted[:user_id].blank? || decrypted[:user_id] != user_id
      raise Encryption::EncryptionError, 'veteran status result user mismatch'
    end

    { status: decrypted[:status]&.to_sym, reason: decrypted[:reason] }
  end

  def status
    result[:status]
  end

  def reason
    result[:reason]
  end

  def confirmed?
    status == :confirmed
  end

  def fields
    { is_veteran: confirmed? || nil }
  end

  # A result is current when it was checked after the active profile was verified and
  # within the validity period.
  def current?(active_profile:)
    return false unless active_profile && active_profile.user_id == user_id

    verified_at = active_profile.verified_at
    return false if verified_at.blank? || checked_at.blank?

    checked_at > verified_at && checked_at > self.class.validity_period.ago
  end

  private

  def parse_payload(plaintext)
    # cause: nil drops the parser error, whose message can include the plaintext.
    parsed = begin
      JSON.parse(plaintext, symbolize_names: true)
    rescue JSON::ParserError, TypeError
      raise Encryption::EncryptionError, INVALID_PAYLOAD_MESSAGE, cause: nil
    end

    unless parsed.is_a?(Hash) && optional_string?(parsed[:status]) &&
           optional_string?(parsed[:reason])
      raise Encryption::EncryptionError, INVALID_PAYLOAD_MESSAGE
    end

    parsed
  end

  def optional_string?(value)
    value.nil? || value.is_a?(String)
  end

  def status_is_storable
    return if STORABLE_STATUSES.include?(status)

    errors.add(:status, :inclusion, value: status)
  end

  def reason_matches_status
    case status
    when :confirmed
      errors.add(:reason, :present) unless reason.nil?
    when :not_confirmed
      errors.add(:reason, :inclusion, value: reason) unless STORABLE_REASONS.include?(reason)
    end
  end

  def encryptor
    VeteranStatus::ResultEncryptor.new
  end
end
