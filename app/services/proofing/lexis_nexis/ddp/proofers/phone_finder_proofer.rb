# frozen_string_literal: true

module Proofing
  module LexisNexis
    module Ddp
      module Proofers
        class PhoneFinderProofer < Proofing::LexisNexis::Ddp::Proofer
          NOT_VERIFIED_TO_NAME = 'Input phone number could not be verified to name'
          VALID_REVIEW_STATUSES = %w[pass review reject].freeze

          private

          def build_result_from_response(verification_response)
            response_body = verification_response.response_body
            vendor_raw_response = raw_response(response_body)
            review_status = response_body['review_status']

            validate_review_status!(review_status)

            parsed_response =
              Proofing::LexisNexis::Ddp::ParsedResponse.new(
                vendor_raw_response,
                review_status: review_status,
              )
            metadata = phone_metadata(response_body, parsed_response)

            AddressResult.new(
              success: phone_verified?(review_status) || bypass_errors?(parsed_response),
              errors: parse_verification_errors(parsed_response),
              exception: nil,
              vendor_name: 'lexisnexis:phone_finder_ddp',
              transaction_id: parsed_response.conversation_id,
              dual_vendor_check_eligible: dual_vendor_check_eligible?(parsed_response),
              result: metadata,
              phone_verified: phone_verified?(review_status),
            )
          end

          def validate_review_status!(review_status)
            return if VALID_REVIEW_STATUSES.include?(review_status)

            raise "Unexpected PhoneFinder review_status value: #{review_status}"
          end

          def build_result_from_exception(exception)
            AddressResult.new(
              success: false,
              errors: {},
              exception: exception,
              vendor_name: 'lexisnexis:phone_finder_ddp',
              phone_verified: false,
            )
          end

          def verification_request(applicant)
            Proofing::LexisNexis::Ddp::Requests::PhoneFinderRequest.new(config:, applicant:)
          end

          def parse_verification_errors(parsed_response)
            errors = Hash.new { |h, k| h[k] = [] }
            parsed_response.verification_errors.each do |key, value|
              errors[key] << value
            end
            errors
          end

          def raw_response(response_body)
            service_block = phone_finder_service_block(response_body)
            raw = service_block.dig('tps_vendor_raw_response')
            return raw if raw

            raise_missing_raw_response_error(service_block)
          end

          def phone_metadata(response_body, parsed_response)
            {
              request_id: parsed_response.request_id,
              carrier: response_body['phonefinder.primary_phone.carrier'],
              deceased: response_body['phonefinder.deceased_indicators'],
              consumer_time_last_seen_with_phones:
                response_body['phonefinder.consumer_time_last_seen_with_phones'],
              phone_verification_msg: response_body['phonefinder.phone_verification_msg'],
              phone_status: response_body['phonefinder.primary_phone.status'],
              phone_type: response_body['phonefinder.primary_phone.phone_type'],
              account_telephone_type: response_body['account_telephone_type'],
              risk_indicator_status:
                response_body['phonefinder.primary_phone.risk_indicator_status'],
              risk_count_high: response_body['phonefinder.primary_phone.risk_count_high'],
              risk_count_med: response_body['phonefinder.primary_phone.risk_count_med'],
              risk_count_low: response_body['phonefinder.primary_phone.risk_count_low'],
              review_status: response_body['review_status'],
            }
          end

          def phone_finder_service_block(body)
            body.dig(
              'integration_hub_results',
              "#{IdentityConfig.store.lexisnexis_threatmetrix_org_id}:#{config.ddp_policy}",
              'Phone Finder',
            ) || {}
          end

          def raise_missing_raw_response_error(service_block)
            if service_block.is_a?(Hash) && service_block['tps_was_timeout'].to_s == 'yes'
              raise Proofing::TimeoutError, 'LexisNexis PhoneFinder DDP timed out'
            end

            raise 'LexisNexis PhoneFinder DDP returned no tps_vendor_raw_response'
          end

          def phone_verified?(review_status)
            review_status == 'pass'
          end

          def bypass_errors?(response)
            return false unless config.bypasses_enabled

            !has_name_verification_error?(response) && only_bypassed_items_failed?(response)
          end

          def dual_vendor_check_eligible?(response)
            has_name_verification_error?(response) && !has_additional_verification_errors?(response)
          end

          def has_name_verification_error?(response)
            !!response
              .verification_errors
              .dig(:'PhoneFinder Checks', 'ProductReason', 'Description')
              &.match?(NOT_VERIFIED_TO_NAME)
          end

          def has_additional_verification_errors?(response)
            response.verification_errors.dig(:PhoneFinder, 'ProductStatus') == 'fail'
          end

          def only_bypassed_items_failed?(response)
            return false unless response.verification_errors.dig(
              :PhoneFinder, 'ProductStatus'
            ) == 'fail'

            items = Array(response.verification_errors.dig(:PhoneFinder, 'Items'))
            failed_items = items.select { |item| item['ItemStatus'] == 'fail' }

            failed_items.any? && failed_items.all? do |item|
              bypassed_items.include?(item['ItemName'])
            end
          end

          def bypassed_items
            IdentityConfig.store.idv_proofing_agent_lexisnexis_phone_finder_bypassed_items
          end
        end
      end
    end
  end
end
