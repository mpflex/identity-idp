# frozen_string_literal: true

module Proofing
  module Resolution
    class ProgressiveProofer
      class InvalidProofingVendorError < StandardError; end

      attr_reader :user_uuid,
                  :user_email,
                  :threatmetrix_plugin,
                  :phone_plugin,
                  :proofing_vendor,
                  :is_proofing_agent

      INSTANT_VERIFY_PROOFING_VENDORS = %i[instant_verify instant_verify_ddp].freeze

      SUPPORTED_RESOLUTION_VENDORS = %i[
        mock
        instant_verify
        instant_verify_ddp
        socure_kyc
      ].freeze

      PROOFING_VENDOR_SP_COST_TOKENS = {
        mock: :mock_resolution,
        instant_verify: :lexis_nexis_resolution,
        instant_verify_ddp: :lexis_nexis_resolution,
        socure_kyc: :socure_resolution,
      }.freeze

      def initialize(user_uuid:, proofing_vendor:, user_email:, analytics:,
                     is_proofing_agent: false)
        @user_uuid = user_uuid
        @user_email = user_email
        @threatmetrix_plugin = Plugins::ThreatMetrixPlugin.new
        @phone_plugin = Plugins::PhonePlugin.new
        @proofing_vendor = proofing_vendor
        @analytics = analytics
        @is_proofing_agent = is_proofing_agent
      end

      # @param [Hash] applicant_pii keys are symbols and values are strings, confidential user info
      # @param [Boolean] ipp_enrollment_in_progress flag that indicates if user will have
      #   both state id address and current residential address verified
      # @param [String] request_ip IP address for request
      # @param [String] threatmetrix_session_id identifies the threatmetrix session
      # @param [JobHelpers::Timer] timer indicates time elapsed to obtain results
      # @param [String] user_uuid user uuid for applicant
      # @param [String] workflow user is in idv or auth workflow
      # @param [String] hybrid_mobile_threatmetrix_session_id identifies the hybrid tmx session
      # @param [String, nil] hybrid_mobile_request_ip IP address for hybrid mobile request
      # @return [ResultAdjudicator] object which contains the logic to determine proofing's result
      def proof(
        applicant_pii:,
        request_ip:,
        threatmetrix_session_id:,
        timer:,
        ipp_enrollment_in_progress:,
        current_sp:,
        workflow:,
        hybrid_mobile_threatmetrix_session_id: nil,
        hybrid_mobile_request_ip: nil
      )
        best_effort_phone = applicant_pii[:best_effort_phone_number_for_socure]
        applicant_pii = applicant_pii.except(:best_effort_phone_number_for_socure)

        device_profiling_result = threatmetrix_plugin.call(
          applicant_pii:,
          current_sp:,
          threatmetrix_session_id:,
          request_ip:,
          timer:,
          user_email:,
          user_uuid:,
          workflow:,
          ddp_policy: IdentityConfig.store.lexisnexis_threatmetrix_policy,
        )

        user_went_through_hybrid_handoff = hybrid_mobile_request_ip.present?
        if FeatureManagement.proofing_device_hybrid_profiling_collecting_enabled? &&
           user_went_through_hybrid_handoff
          hybrid_mobile_device_profiling_result = threatmetrix_plugin.call(
            applicant_pii:,
            current_sp:,
            threatmetrix_session_id: hybrid_mobile_threatmetrix_session_id,
            request_ip: hybrid_mobile_request_ip,
            timer:,
            user_email:,
            user_uuid:,
            workflow: :"#{workflow}_hybrid_handoff",
            ddp_policy: IdentityConfig.store.lexisnexis_threatmetrix_hybrid_handoff_policy,
          )
        end

        resolution = proof_resolution_with_failover(
          applicant_pii:,
          current_sp:,
          ipp_enrollment_in_progress:,
          timer:,
        )

        phone_result = phone_plugin.call(
          applicant_pii:,
          current_sp:,
          residential_address_resolution_result: resolution[:residential_resolution_result],
          state_id_address_resolution_result: resolution[:resolution_result],
          best_effort_phone:,
          timer:,
          user_email:,
          is_proofing_agent:,
        )

        ResultAdjudicator.new(
          device_profiling_result:,
          hybrid_mobile_device_profiling_result:,
          ipp_enrollment_in_progress:,
          **resolution,
          phone_result:,
          ipp_current_address_matches_id: applicant_pii[:ipp_current_address_matches_id],
          applicant_pii:,
          precheck_phone_number: phone_plugin.phone_number,
        )
      end

      def instant_verify_bypass_for(state_id_address_resolution_result, vendor:)
        return unless is_proofing_agent &&
                      INSTANT_VERIFY_PROOFING_VENDORS.include?(vendor) &&
                      IdentityConfig.store.ssa_instant_verify_bypass_error_codes.present?

        ProofingAgent::InstantVerify::ResolutionFailureBypass.new(
          resolution_result: state_id_address_resolution_result,
          bypass_error_codes: IdentityConfig.store.ssa_instant_verify_bypass_error_codes,
        )
      end

      # Only returned resolution failures trigger failover. Provider exceptions keep propagating.
      def proof_resolution_with_failover(
        applicant_pii:,
        current_sp:,
        ipp_enrollment_in_progress:,
        timer:
      )
        vendors = failover_selected? ? resolution_vendors : [proofing_vendor]
        failover_available = vendors.many?
        attempts = {}
        resolution = nil
        arguments = { applicant_pii:, current_sp:, ipp_enrollment_in_progress: }
        vendors.each do |vendor|
          attempt_timer = failover_available ? JobHelpers::Timer.new : timer
          begin
            resolution = resolve_identity(vendor:, **arguments, timer: attempt_timer)
          ensure
            if failover_available
              attempt_timer.results.each do |stage, duration|
                timer.results["#{stage} #{vendor}"] = duration
                timer.results[stage] = (timer.results.fetch(stage, 0) + duration).round(2)
              end
            end
          end
          attempts[vendor] = vendor_call_results(
            resolution, applicant_pii:, ipp_enrollment_in_progress:
          )
          break unless failover_available

          decision = ResolutionDecision.new(
            **resolution,
            applicant_pii:,
            ipp_enrollment_in_progress:,
            ipp_current_address_matches_id: applicant_pii[:ipp_current_address_matches_id],
          )
          break if decision.success?
        end
        resolution.merge(resolution_attempts: attempts, failover_available:)
      end

      # Keeps only the results that came from a vendor call. Outside in-person proofing the
      # residential address plugin returns a placeholder. The state ID address plugin returns a
      # placeholder when the residential address failed, and reuses the residential result when
      # addresses match.
      def vendor_call_results(resolution, applicant_pii:, ipp_enrollment_in_progress:)
        state_id_result_reused = ipp_enrollment_in_progress &&
                                 applicant_pii[:ipp_current_address_matches_id] == true
        {
          residential_resolution_result: resolution[:residential_resolution_result],
          resolution_result: (resolution[:resolution_result] unless state_id_result_reused),
        }.compact.reject do |_, result|
          %w[ResidentialAddressNotRequired ResolutionCannotPass].include?(result.vendor_name)
        end
      end

      # Rolled once per submission. rand is in [0, 1), so 0 never selects and 100 always does.
      def failover_selected?
        (rand * 100) < IdentityConfig.store.idv_resolution_failover_enabled_percent
      end

      # The assigned vendor first, then the fallbacks in traffic order.
      def resolution_vendors
        [proofing_vendor, *fallback_vendors_by_traffic].uniq
      end

      # Vendors with configured traffic share, highest share first.
      # Equal shares keep bucket order.
      # Mock is never a fallback.
      def fallback_vendors_by_traffic
        shares = vendor_traffic_shares
        bucket_order = shares.keys
        eligible_vendors = bucket_order.select do |vendor|
          shares[vendor].positive? && vendor != :mock
        end
        eligible_vendors.sort_by { |vendor| [-shares[vendor], bucket_order.index(vendor)] }
      end

      # Traffic share for each vendor bucket, from config.
      # Unassigned traffic goes to the default vendor.
      def vendor_traffic_shares
        vendor_ab_test =
          is_proofing_agent ? AbTests::PROOFING_AGENT_PROOFING_VENDOR : AbTests::PROOFING_VENDOR
        default_vendor = vendor_ab_test.default_bucket
        shares = vendor_ab_test.buckets.dup
        unassigned_share = 100 - shares.values.sum
        shares[default_vendor] = shares.fetch(default_vendor, 0) + unassigned_share
        shares
      end

      # Resolves the full identity (name, DOB, SSN, address) with one vendor. In-person enrollments
      # resolve both the residential and the document address, so this is the unit failover retries.
      def resolve_identity(vendor:, applicant_pii:, current_sp:, ipp_enrollment_in_progress:,
                           timer:)
        residential_address_resolution_result = residential_address_plugin(vendor).call(
          applicant_pii:, current_sp:, ipp_enrollment_in_progress:, timer:,
        )
        state_id_address_resolution_result = state_id_address_plugin(
          vendor, mdl_bypasses_eligible: mdl_bypasses_eligible?(applicant_pii)
        ).call(
          applicant_pii:, current_sp:, ipp_enrollment_in_progress:, timer:,
          residential_address_resolution_result:
        )
        apply_instant_verify_bypass(
          residential_resolution_result: residential_address_resolution_result,
          resolution_result: state_id_address_resolution_result,
          proofing_vendor: vendor,
          resolution_bypassed: false,
        )
      end

      # For proofing agents, treats an Instant Verify failure on only bypassable checks as passing.
      def apply_instant_verify_bypass(resolution)
        bypass = instant_verify_bypass_for(
          resolution[:resolution_result], vendor: resolution[:proofing_vendor]
        )
        return resolution unless bypass&.bypassable?

        bypassed_result = bypass.bypassed_resolution_result
        # Without a separate residential address both results are the same Instant Verify result
        residential_is_state_id_result =
          resolution[:residential_resolution_result].equal?(resolution[:resolution_result])
        resolution.merge(
          resolution_result: bypassed_result,
          residential_resolution_result: residential_is_state_id_result ?
            bypassed_result : resolution[:residential_resolution_result],
          resolution_bypassed: true,
        )
      end

      def residential_address_plugin(vendor = proofing_vendor)
        @residential_address_plugins ||= {}
        @residential_address_plugins[vendor] ||= Plugins::ResidentialAddressPlugin.new(
          proofer: create_proofer(vendor),
          sp_cost_token: sp_cost_token(vendor),
        )
      end

      def state_id_address_plugin(vendor = proofing_vendor, mdl_bypasses_eligible: false)
        @state_id_address_plugins ||= {}
        @state_id_address_plugins[vendor] ||= Plugins::StateIdAddressPlugin.new(
          proofer: create_proofer(vendor, mdl_bypasses_eligible:),
          sp_cost_token: sp_cost_token(vendor),
        )
      end

      def create_proofer(vendor = proofing_vendor, mdl_bypasses_eligible: false)
        case vendor
        when :instant_verify then create_instant_verify_proofer(mdl_bypasses_eligible:)
        when :instant_verify_ddp then create_instant_verify_ddp_proofer(mdl_bypasses_eligible:)
        when :mock then create_mock_proofer
        when :socure_kyc then create_socure_proofer
        else
          raise InvalidProofingVendorError, "#{vendor} is not a valid proofing vendor"
        end
      end

      def create_instant_verify_proofer(mdl_bypasses_eligible: false)
        proofer = Proofing::LexisNexis::InstantVerify::Proofer.new(
          LexisNexis::Config.new(
            instant_verify_workflow: IdentityConfig.store.lexisnexis_instant_verify_workflow,
            account_id: IdentityConfig.store.lexisnexis_account_id,
            base_url: IdentityConfig.store.lexisnexis_base_url,
            username: IdentityConfig.store.lexisnexis_username,
            password: IdentityConfig.store.lexisnexis_password,
            hmac_key_id: IdentityConfig.store.lexisnexis_hmac_key_id,
            hmac_secret_key: IdentityConfig.store.lexisnexis_hmac_secret_key,
            request_mode: IdentityConfig.store.lexisnexis_request_mode,
          ),
          @analytics,
        )

        # Wrap the proofer with bypass behavior if the document type is mDL
        if mdl_bypasses_enabled? && mdl_bypasses_eligible
          proofer = LexisNexis::Decorators::InstantVerify::WithMdlBypasses.new(proofer)
        end

        proofer
      end

      def create_instant_verify_ddp_proofer(mdl_bypasses_eligible: false)
        proofer = Proofing::LexisNexis::Ddp::Proofers::InstantVerifyProofer.new(
          api_key: IdentityConfig.store.lexisnexis_threatmetrix_api_key,
          org_id: IdentityConfig.store.lexisnexis_threatmetrix_org_id,
          base_url: IdentityConfig.store.lexisnexis_threatmetrix_base_url,
          ddp_policy: IdentityConfig.store.lexisnexis_instant_verify_ddp_policy,
        )

        # Wrap the proofer with bypass behavior if the document type is mDL
        if mdl_bypasses_enabled? && mdl_bypasses_eligible
          proofer = LexisNexis::Decorators::InstantVerify::WithMdlBypasses.new(proofer)
        end

        proofer
      end

      def mdl_bypasses_enabled?
        IdentityConfig.store.idv_lexis_nexis_instant_verify_mdl_bypass_error_codes.present?
      end

      def mdl_bypasses_eligible?(applicant_pii)
        return false unless applicant_pii.present?

        applicant_pii[:document_type_received] == Idp::Constants::DocumentTypes::MDL &&
          applicant_pii[:address_edited] == false
      end

      def create_mock_proofer
        Proofing::Mock::ResolutionMockClient.new
      end

      def create_socure_proofer
        Proofing::Socure::IdPlus::Proofers::KycProofer.new(
          Proofing::Socure::IdPlus::Config.new(
            user_uuid:,
            user_email:,
            api_key: IdentityConfig.store.socure_idplus_api_key,
            base_url: IdentityConfig.store.socure_idplus_base_url,
            timeout: IdentityConfig.store.socure_idplus_timeout_in_seconds,
          ),
          @analytics,
          is_proofing_agent:,
        )
      end

      def sp_cost_token(vendor = proofing_vendor)
        PROOFING_VENDOR_SP_COST_TOKENS[vendor].tap do |token|
          if !token.present?
            raise InvalidProofingVendorError,
                  "No cost token present for proofing vendor #{vendor}"
          end
        end
      end
    end
  end
end
