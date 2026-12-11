# frozen_string_literal: true

module VeteranStatus
  # Reads only a current, consented OAuth pair from the same attempt. Legacy status-only
  # results and mixed timestamps are not presented as a combined refresh. No PII is needed.
  class StoredVerification
    Snapshot = RedactedStruct.new(
      :confirmation_result, :service_history_result, :checked_at, keyword_init: true
    ).freeze
    private_constant :Snapshot

    def initialize(user:)
      @user = user
    end

    def call
      profile = @user.active_profile
      return unless profile && UserConsentVeteranStatus.retrieve_granted?(@user)

      status = VeteranStatusResult.find_by(user_id: @user.id)
      history = VeteranServiceHistoryResult.find_by(user_id: @user.id)
      return unless status&.source == LighthouseVerificationClient::STATUS_SOURCE &&
                    history&.source == ServiceHistoryResult::SOURCE &&
                    status.checked_at == history.checked_at &&
                    status.current?(active_profile: profile) &&
                    history.current?(active_profile: profile)

      values = status.result
      return if values[:status] == :confirmed && !values[:reason].nil?

      confirmation = ConfirmationResult.from_response_body(
        { 'veteran_status' => values[:status]&.to_s, 'not_confirmed_reason' => values[:reason] },
        checked_at: status.checked_at,
      ).with(source: status.source)
      return if confirmation.status == :error

      Snapshot.new(
        confirmation_result: confirmation, service_history_result: history.result,
        checked_at: status.checked_at
      )
    rescue Encryption::EncryptionError
      nil
    end
  end
end
