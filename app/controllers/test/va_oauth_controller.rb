# frozen_string_literal: true

module Test
  # A mock VA consent page for VeteranStatus::Mock::OauthMockClient, in development and test
  # only. It stands in for VA's sign-in and approval: approving returns to the callback with a
  # scenario code, and denying returns access_denied, as VA does. It always redirects to this
  # host's callback path and ignores any redirect URI it is given. Unknown input is rejected
  # rather than defaulting to a result.
  class VaOauthController < ApplicationController
    DECISIONS = %w[approve deny].freeze

    prepend_before_action :render_not_found, unless: :mock_enabled?

    def new
      @state = state
      @scenarios = VeteranStatus::Mock::VaScenarios::SCENARIOS
    end

    def create
      return head :bad_request unless valid_decision?

      callback_path = VeteranStatus::Mock::OauthMockClient::CALLBACK_PATH
      redirect_to "#{callback_path}?#{callback_query.to_query}"
    end

    private

    def mock_enabled?
      IdentityConfig.store.enable_test_routes &&
        IdentityConfig.store.va_lighthouse_verification_mock_enabled
    end

    def valid_decision?
      DECISIONS.include?(params[:decision]) &&
        (params[:decision] == 'deny' || scenario.present?)
    end

    def callback_query
      if params[:decision] == 'deny'
        { error: 'access_denied', state: }
      else
        { code: VeteranStatus::Mock::VaScenarios.code_for(scenario), state: }
      end
    end

    def scenario
      params[:scenario] if VeteranStatus::Mock::VaScenarios::SCENARIOS.include?(params[:scenario])
    end

    def state
      params[:state].is_a?(String) ? params[:state] : ''
    end
  end
end
