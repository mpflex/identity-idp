# frozen_string_literal: true

module Proofing
  module LexisNexis
    module PhoneFinder
      class Proofer
        include AbTestingConcern

        NOT_VERIFIED_TO_NAME = 'Input phone number could not be verified to name'

        attr_reader :config

        def initialize(config)
          @config = LexisNexis::Config.new(config)
        end

        def proof(applicant)
          response = verification_request(config: config, applicant: applicant).send_request
          build_result_from_response(response)
        rescue => exception
          NewRelic::Agent.notice_error(exception)
          AddressResult.new(
            success: false,
            errors: {},
            exception: exception,
            vendor_name: 'lexisnexis:phone_finder',
            phone_verified: false,
          )
        end

        private

        def verification_request(config:, applicant:)
          rdp_version = ab_test_bucket(
            :PHONE_FINDER_RDP_VERSION,
            user: user(applicant[:uuid]),
            service_provider: nil,
            current_session: nil,
            current_user_session: nil,
          )

          case rdp_version
          when :rdp_v3
            VerificationRequestRdpV3.new(config: config, applicant: applicant)
          else
            VerificationRequest.new(config: config, applicant: applicant)
          end
        end

        def user(uuid)
          User.find_by(uuid:)
        end

        def build_result_from_response(verification_response)
          status = verification_response.verification_status
          errors = verification_response.verification_errors

          AddressResult.new(
            success: phone_verified?(status) ||
              bypass_errors?(errors),
            errors: parse_errors(errors),
            exception: nil,
            vendor_name: 'lexisnexis:phone_finder',
            transaction_id: verification_response.conversation_id,
            reference: verification_response.reference,
            vendor_workflow: config.phone_finder_workflow,
            phone_verified: phone_verified?(status),
          )
        end

        def phone_verified?(verification_status)
          verification_status == 'passed'
        end

        def bypass_errors?(verification_errors)
          return false unless config.bypasses_enabled

          !has_name_error?(verification_errors) &&
            only_bypassed_items_failed?(verification_errors)
        end

        def has_name_error?(verification_errors)
          !!verification_errors
            .dig(:'PhoneFinder Checks', 'ProductReason', 'Description')
            &.match?(NOT_VERIFIED_TO_NAME)
        end

        def only_bypassed_items_failed?(verification_errors)
          return false unless verification_errors.dig(
            :PhoneFinder, 'ProductStatus'
          ) == 'fail'

          items = Array(verification_errors.dig(:PhoneFinder, 'Items'))
          failed_items = items.select { |item| item['ItemStatus'] == 'fail' }

          failed_items.any? && failed_items.all? do |item|
            bypassed_items.include?(item['ItemName'])
          end
        end

        def bypassed_items
          IdentityConfig.store.idv_proofing_agent_lexisnexis_phone_finder_bypassed_items
        end

        def parse_errors(verification_errors)
          errors = Hash.new { |h, k| h[k] = [] }
          verification_errors.each do |key, value|
            errors[key] << value
          end
          errors
        end
      end
    end
  end
end
