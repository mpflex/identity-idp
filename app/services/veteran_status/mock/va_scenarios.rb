# frozen_string_literal: true

module VeteranStatus
  module Mock
    # The outcomes the mock VA consent page (Test::VaOauthController) offers. The chosen
    # scenario travels in the mock authorization code, then in the mock access token, so the
    # mock OAuth and service history clients agree on it without any shared state. Codes and
    # tokens have distinct prefixes, so one is never accepted as the other. All data is
    # synthetic.
    module VaScenarios
      FOUND = 'found'
      NO_SERVICE_HISTORY = 'no_service_history'
      NO_DISABILITY_RATING = 'no_disability_rating'
      DISABILITY_RATING_ERROR = 'disability_rating_error'
      NOT_IDENTIFIABLE = 'not_identifiable'
      SERVICE_HISTORY_ERROR = 'service_history_error'
      STATUS_ERROR = 'status_error'
      NOT_TITLE_38 = 'not_title_38'
      MORE_RESEARCH_REQUIRED = 'more_research_required'
      NOT_CONFIRMED_ERROR = 'not_confirmed_error'
      MISSING_SCOPE = 'missing_scope'
      INVALID_ID_TOKEN = 'invalid_id_token'
      TOKEN_ERROR = 'token_error'

      SCENARIOS = [
        FOUND,
        NO_SERVICE_HISTORY,
        NO_DISABILITY_RATING,
        DISABILITY_RATING_ERROR,
        NOT_IDENTIFIABLE,
        SERVICE_HISTORY_ERROR,
        STATUS_ERROR,
        NOT_TITLE_38,
        MORE_RESEARCH_REQUIRED,
        NOT_CONFIRMED_ERROR,
        MISSING_SCOPE,
        INVALID_ID_TOKEN,
        TOKEN_ERROR,
      ].freeze

      CODE_PREFIX = 'mock-va-code-'
      TOKEN_PREFIX = 'mock-va-token-'

      module_function

      def code_for(scenario)
        "#{CODE_PREFIX}#{known!(scenario)}"
      end

      def token_for(scenario)
        "#{TOKEN_PREFIX}#{known!(scenario)}"
      end

      # @return [String, nil] the scenario, or nil for anything the mock did not issue
      def scenario_for_code(code)
        scenario_with_prefix(code, CODE_PREFIX)
      end

      # @return [String, nil] the scenario, or nil for anything the mock did not issue
      def scenario_for_token(token)
        scenario_with_prefix(token, TOKEN_PREFIX)
      end

      def scenario_with_prefix(value, prefix)
        return nil unless value.is_a?(String) && value.start_with?(prefix)

        scenario = value.delete_prefix(prefix)
        scenario if SCENARIOS.include?(scenario)
      end

      def known!(scenario)
        raise ArgumentError, "unknown scenario: #{scenario}" unless SCENARIOS.include?(scenario)

        scenario
      end

      private_class_method :scenario_with_prefix, :known!
    end
  end
end
