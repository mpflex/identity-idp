# frozen_string_literal: true

module VeteranStatus
  # Reads a consented, current snapshot without caching associations or modifying storage.
  class StoredResult
    Snapshot = RedactedStruct.new(:status, :reason, :checked_at, keyword_init: true).freeze
    private_constant :Snapshot

    def initialize(user:)
      @user = user
    end

    def call
      profile = @user.active_profile
      return unless profile && UserConsentVeteranStatus.retrieve_granted?(@user)

      record = VeteranStatusResult.find_by(user_id: @user.id)
      return unless record&.current?(active_profile: profile)

      result = record.result
      case result[:status]
      when :confirmed
        return unless result[:reason].nil?
      when :not_confirmed
        reason = result[:reason]
        reason = ConfirmationResult::UNRECOGNIZED_REASON unless
          ConfirmationResult::NOT_CONFIRMED_REASONS.include?(reason)
      else
        return
      end

      Snapshot.new(status: result[:status], reason:, checked_at: record.checked_at)
    rescue Encryption::EncryptionError
      nil
    end
  end
end
