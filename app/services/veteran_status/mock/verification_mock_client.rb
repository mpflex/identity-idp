# frozen_string_literal: true

module VeteranStatus
  module Mock
    # Stands in for VeteranStatus::LighthouseVerificationClient. The result is chosen by the
    # scenario in a token from VeteranStatus::Mock::OauthMockClient (see VaScenarios). The
    # found scenario's synthetic responses go through the real rules in
    # VeteranStatus::ServiceHistoryResult and VeteranStatus::DisabilityRatingResult. It makes
    # no HTTP call and holds no real data.
    class VerificationMockClient
      # Synthetic, in VA's response shape, including fields the marker rules drop.
      FOUND_BODY = {
        'data' => [
          {
            'id' => 'mock-episode-2',
            'type' => 'service-history-episodes',
            'attributes' => {
              'first_name' => 'Mockfirst',
              'last_name' => 'Mocklast',
              'branch_of_service' => 'Air Force',
              'component_of_service' => 'Air Force',
              'service_type' => 'Active Duty',
              'start_date' => '2008-01-15',
              'end_date' => '2016-06-30',
              'pay_grade' => 'E06',
              'discharge_status' => 'honorable',
              'separation_reason' => 'MOCK SEPARATION REASON',
              'service_episode_combat_pay' => false,
              'deployments' => [
                { 'start_date' => '2010-03-01', 'end_date' => '2010-09-01', 'location' => 'QAT' },
              ],
            },
          },
          {
            'id' => 'mock-episode-1',
            'type' => 'service-history-episodes',
            'attributes' => {
              'first_name' => 'Mockfirst',
              'last_name' => 'Mocklast',
              'branch_of_service' => 'Army',
              'component_of_service' => 'Army Reserve',
              'service_type' => 'Reserve',
              'start_date' => '2002-05-01',
              'end_date' => '2007-12-31',
              'pay_grade' => 'E04',
              'discharge_status' => 'honorable',
              'separation_reason' => 'MOCK SEPARATION REASON',
              'service_episode_combat_pay' => true,
              'deployments' => [],
            },
          },
        ],
        'military_summary' => {
          'first_name' => 'Mockfirst',
          'last_name' => 'Mocklast',
          'active_duty_status' => 'N',
          'combat_service_indicator' => true,
          'duty_status_code' => '02',
          'duty_status_text' => 'Not on active duty',
          'total_number_of_regular_active_duty_days' => 3089,
          'total_number_of_reserve_active_duty_days' => 180,
          'total_number_of_guard_active_duty_days' => 0,
          'total_number_of_training_days' => 120,
        },
      }.freeze

      # Synthetic, in VA's disability rating summary shape, including fields the rules drop.
      DISABILITY_RATING_BODY = {
        'data' => {
          'id' => 'mock-icn',
          'type' => 'disability-rating',
          'attributes' => {
            'combined_disability_rating' => 70,
            'combined_effective_date' => '2017-04-01',
            'legal_effective_date' => '2017-04-01',
            'individual_ratings' => [
              {
                'decision' => 'Service Connected',
                'disability_rating_id' => 'mock-rating-1',
                'effective_date' => '2017-04-01',
                'rating_end_date' => nil,
                'rating_percentage' => 50,
                'static_ind' => true,
              },
            ],
          },
        },
      }.freeze

      NO_DISABILITY_RATING_BODY = {
        'data' => {
          'id' => 'mock-icn',
          'type' => 'disability-rating',
          'attributes' => { 'combined_disability_rating' => nil },
        },
      }.freeze

      def initialize(clock: -> { Time.zone.now })
        @clock = clock
      end

      # @return [VeteranStatus::ServiceHistoryResult]
      def fetch(access_token:)
        checked_at = @clock.call
        unless IdentityConfig.store.enable_test_routes
          return ServiceHistoryResult.error(reason: 'not_configured', checked_at:)
        end
        if access_token.blank?
          return ServiceHistoryResult.error(reason: 'missing_token', checked_at:)
        end

        case VaScenarios.scenario_for_token(access_token)
        when VaScenarios::FOUND, VaScenarios::STATUS_ERROR, VaScenarios::NOT_TITLE_38,
             VaScenarios::MORE_RESEARCH_REQUIRED, VaScenarios::NOT_CONFIRMED_ERROR,
             VaScenarios::NO_DISABILITY_RATING, VaScenarios::DISABILITY_RATING_ERROR
          ServiceHistoryResult.from_response_body(FOUND_BODY, checked_at:)
        when VaScenarios::NO_SERVICE_HISTORY
          ServiceHistoryResult.from_response_body({ 'data' => [] }, checked_at:)
        when VaScenarios::NOT_IDENTIFIABLE
          ServiceHistoryResult.not_found(checked_at:)
        when VaScenarios::SERVICE_HISTORY_ERROR
          ServiceHistoryResult.error(reason: 'server_error', checked_at:)
        else
          ServiceHistoryResult.error(reason: 'unauthorized', checked_at:)
        end
      end
      alias_method :service_history, :fetch

      # @return [VeteranStatus::DisabilityRatingResult]
      def disability_rating(access_token:)
        checked_at = @clock.call
        unless IdentityConfig.store.enable_test_routes
          return DisabilityRatingResult.error(reason: 'not_configured', checked_at:)
        end
        if access_token.blank?
          return DisabilityRatingResult.error(reason: 'missing_token', checked_at:)
        end

        case VaScenarios.scenario_for_token(access_token)
        when VaScenarios::FOUND, VaScenarios::NO_SERVICE_HISTORY,
             VaScenarios::SERVICE_HISTORY_ERROR, VaScenarios::STATUS_ERROR,
             VaScenarios::NOT_TITLE_38, VaScenarios::MORE_RESEARCH_REQUIRED,
             VaScenarios::NOT_CONFIRMED_ERROR
          DisabilityRatingResult.from_response_body(DISABILITY_RATING_BODY, checked_at:)
        when VaScenarios::NO_DISABILITY_RATING
          DisabilityRatingResult.from_response_body(NO_DISABILITY_RATING_BODY, checked_at:)
        when VaScenarios::DISABILITY_RATING_ERROR
          DisabilityRatingResult.error(reason: 'server_error', checked_at:)
        when VaScenarios::NOT_IDENTIFIABLE
          DisabilityRatingResult.not_found(checked_at:)
        else
          DisabilityRatingResult.error(reason: 'unauthorized', checked_at:)
        end
      end

      def status(access_token:)
        checked_at = @clock.call
        reason = if !IdentityConfig.store.enable_test_routes
                   'not_configured'
                 elsif access_token.blank?
                   'missing_token'
                 end
        return status_error(reason, checked_at:) if reason

        scenario = VaScenarios.scenario_for_token(access_token)
        reasons = {
          VaScenarios::NOT_IDENTIFIABLE => 'PERSON_NOT_FOUND',
          VaScenarios::NOT_TITLE_38 => 'NOT_TITLE_38',
          VaScenarios::MORE_RESEARCH_REQUIRED => 'MORE_RESEARCH_REQUIRED',
          VaScenarios::NOT_CONFIRMED_ERROR => 'ERROR',
        }
        if reasons.key?(scenario)
          ConfirmationResult.new(
            status: :not_confirmed, reason: reasons[scenario],
            source: LighthouseVerificationClient::STATUS_SOURCE, checked_at:
          )
        elsif [VaScenarios::FOUND, VaScenarios::NO_SERVICE_HISTORY,
               VaScenarios::SERVICE_HISTORY_ERROR, VaScenarios::NO_DISABILITY_RATING,
               VaScenarios::DISABILITY_RATING_ERROR].include?(scenario)
          ConfirmationResult.new(
            status: :confirmed, reason: nil,
            source: LighthouseVerificationClient::STATUS_SOURCE, checked_at:
          )
        else
          status_error(
            scenario == VaScenarios::STATUS_ERROR ? 'server_error' : 'unauthorized',
            checked_at:,
          )
        end
      end

      private

      def status_error(reason, checked_at:)
        ConfirmationResult.error(reason:, checked_at:)
          .with(source: LighthouseVerificationClient::STATUS_SOURCE)
      end
    end
  end
end
