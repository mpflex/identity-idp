# frozen_string_literal: true

module VeteranStatus
  module Mock
    # Stands in for VeteranStatus::LighthouseOauthClient. Instead of VA, it sends the user to
    # the mock VA consent page (Test::VaOauthController) on this host, which returns to the
    # callback with a scenario code. Exchanging that code issues a mock token that
    # VeteranStatus::Mock::VerificationMockClient understands. See VaScenarios.
    #
    # It makes no HTTP call, holds no real data, and works only where test routes exist.
    # Routes are drawn at boot, so #configured? also checks the route helper exists.
    class OauthMockClient
      CALLBACK_PATH = '/account/veteran_status/callback'

      def configured?
        IdentityConfig.store.enable_test_routes &&
          Rails.application.routes.url_helpers.respond_to?(:test_va_oauth_authorize_path)
      end

      # @param [VeteranStatus::OauthAuthorizationRequest] authorization_request
      # @return [String] the path of the mock VA consent page
      # @raise [VeteranStatus::LighthouseOauthClient::NotConfiguredError]
      # The mock consent page is on this host, so 'self' already covers it.
      def form_action_origins
        []
      end

      def authorization_url(authorization_request)
        raise LighthouseOauthClient::NotConfiguredError unless configured?

        Rails.application.routes.url_helpers.test_va_oauth_authorize_path(
          state: authorization_request.state,
        )
      end

      # @return [VeteranStatus::OauthTokenResult]
      def exchange_code(code:, authorization_request:)
        return OauthTokenResult.error(reason: 'not_configured') unless configured?

        scenario = VaScenarios.scenario_for_code(code)
        return OauthTokenResult.error(reason: 'bad_request') if !scenario || !authorization_request

        case scenario
        when VaScenarios::MISSING_SCOPE
          OauthTokenResult.error(reason: 'insufficient_scope')
        when VaScenarios::INVALID_ID_TOKEN
          OauthTokenResult.error(reason: 'invalid_id_token')
        when VaScenarios::TOKEN_ERROR
          OauthTokenResult.error(reason: 'server_error')
        else
          OauthTokenResult.success(
            access_token: VaScenarios.token_for(scenario),
            scopes: LighthouseOauthClient::SCOPES,
          )
        end
      end

      # @return [Boolean]
      def revoke(access_token:)
        configured? && access_token.present?
      end
    end
  end
end
