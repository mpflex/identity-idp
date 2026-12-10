# frozen_string_literal: true

module VeteranStatus
  # Picks the VA OAuth and Service History clients. Mock and real clients always come as a
  # pair, since a mock token only works with the mock API. This reads only
  # va_lighthouse_verification_mock_enabled: callers must gate on the feature flag before
  # building a client.
  module VaClientFactory
    def self.oauth_client
      mock? ? Mock::OauthMockClient.new : LighthouseOauthClient.new
    end

    def self.service_history_client(clock: -> { Time.zone.now })
      if mock?
        Mock::ServiceHistoryMockClient.new(clock:)
      else
        LighthouseServiceHistoryClient.new(clock:)
      end
    end

    def self.mock?
      IdentityConfig.store.va_lighthouse_verification_mock_enabled
    end
    private_class_method :mock?
  end
end
