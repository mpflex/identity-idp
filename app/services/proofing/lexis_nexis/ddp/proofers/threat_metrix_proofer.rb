# frozen_string_literal: true

module Proofing
  module LexisNexis
    module Ddp
      module Proofers
        class ThreatMetrixProofer < Proofing::LexisNexis::Ddp::Proofer
          VALID_REVIEW_STATUSES = %w[pass review reject].freeze

          private

          def build_result_from_response(verification_response)
            result = Proofing::DdpResult.new
            body = verification_response.response_body

            result.transaction_id = body['request_id']
            request_result = body['request_result']
            review_status = body['review_status']

            validate_review_status!(review_status)

            result.review_status = review_status
            result.add_error(:request_result, request_result) unless request_result == 'success'
            result.add_error(:review_status, review_status) unless review_status == 'pass'
            result.account_lex_id = body['account_lex_id']
            result.response_body = body.merge(
              'smart_learning_policy_score' => smart_learning_policy_score(body),
            ).compact
            result.session_id = body['session_id']

            result.success = !result.errors?
            result.client = 'lexisnexis'

            result
          end

          def build_result_from_exception(exception)
            Proofing::DdpResult.new(success: false, exception: exception)
          end

          def smart_learning_policy_score(body)
            policy_paths = body.dig('policy_details_api', 'policy_detail_api')
            return unless policy_paths.is_a?(Array)

            evaluated_policy = policy_paths.find do |path|
              path.is_a?(Hash) && path['type'] == 'champion'
            end

            smart_learning = evaluated_policy&.dig('smartlearning')
            return unless smart_learning.is_a?(Hash)

            smart_learning['score']
          end

          def verification_request(applicant)
            Proofing::LexisNexis::Ddp::Requests::ThreatMetrixRequest.new(config:, applicant:)
          end

          def validate_review_status!(review_status)
            return if VALID_REVIEW_STATUSES.include?(review_status)

            raise "Unexpected ThreatMetrix review_status value: #{review_status}"
          end
        end
      end
    end
  end
end
