# frozen_string_literal: true

module VeteranStatus
  # Picks the veteran status confirmation client. This reads only
  # va_lighthouse_confirmation_mock_enabled. It does NOT read va_lighthouse_confirmation_enabled:
  # callers must gate on that flag before building a client.
  module ConfirmationClientFactory
    def self.build(clock: -> { Time.zone.now })
      if IdentityConfig.store.va_lighthouse_confirmation_mock_enabled
        Mock::ConfirmationMockClient.new(clock:)
      else
        LighthouseConfirmationClient.new(clock:)
      end
    end
  end
end
