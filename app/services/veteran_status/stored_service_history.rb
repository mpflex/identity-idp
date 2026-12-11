# frozen_string_literal: true

module VeteranStatus
  # Reads only a consented, current history snapshot, without trusting cached associations
  # or modifying storage. A not-found snapshot carries no inference about veteran status.
  class StoredServiceHistory
    Snapshot = RedactedStruct.new(
      :status, :episodes, :military_summary, :checked_at, keyword_init: true
    ).freeze
    private_constant :Snapshot

    def initialize(user:)
      @user = user
    end

    def call
      profile = @user.active_profile
      return unless profile && UserConsentVeteranStatus.retrieve_granted?(@user)

      record = VeteranServiceHistoryResult.find_by(user_id: @user.id)
      return unless record&.current?(active_profile: profile)

      result = record.result
      Snapshot.new(
        status: result.status,
        episodes: result.episodes,
        military_summary: result.military_summary,
        checked_at: record.checked_at,
      )
    rescue Encryption::EncryptionError
      nil
    end
  end
end
