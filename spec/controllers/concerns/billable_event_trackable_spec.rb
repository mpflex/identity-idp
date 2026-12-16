require 'rails_helper'

RSpec.describe BillableEventTrackable do
  let(:fake_controller_class) do
    Data.define(
      :ial_context,
      :current_sp,
      :current_user,
      :request_id,
      :user_session,
      :sp_session,
      :resolved_authn_context_result,
      :session,
      :identity_authorization_code,
      :authorization_dpop_jkt,
      :resource,
      :asserted_ial_acr,
      :asserted_aal_acr,
    ) do
      include BillableEventTrackable
    end
  end

  let(:current_user) { create(:user, profiles: [active_profile]) }
  let(:current_sp) { create(:service_provider) }
  let(:ial_context) { IalContext.new(ial: 1, service_provider: current_sp) }
  let(:request_id) { SecureRandom.hex }
  let(:identity_authorization_code) { nil }
  let(:authorization_dpop_jkt) { nil }
  let(:resource) { nil }
  let(:asserted_ial_acr) { Saml::Idp::Constants::IAL_VERIFIED_ACR }
  let(:asserted_aal_acr) { Saml::Idp::Constants::AAL2_AUTHN_CONTEXT_CLASSREF }
  let(:session_started_at) { 5.minutes.ago }
  let(:profile_sp) { create(:service_provider) }
  let(:active_profile) do
    create(
      :profile,
      :active,
      :verified,
      initiating_service_provider: profile_sp,
    )
  end
  let(:resolved_authn_context_result) { double(identity_proofing?: false) }

  around do |ex|
    freeze_time { ex.run }
  end

  subject(:instance) do
    fake_controller_class.new(
      ial_context:,
      current_sp:,
      current_user:,
      request_id:,
      user_session: {},
      resolved_authn_context_result:,
      sp_session: {
        issuer: current_sp.issuer,
      },
      session: {
        session_started_at:,
      },
      identity_authorization_code:,
      authorization_dpop_jkt:,
      resource:,
      asserted_ial_acr:,
      asserted_aal_acr:,
    )
  end

  describe '#track_billing_events' do
    it 'does not fail if SpReturnLog row already exists' do
      SpReturnLog.create(
        request_id: request_id,
        user_id: current_user.id,
        billable: true,
        ial: ial_context.ial,
        issuer: current_sp.issuer,
        returned_at: Time.zone.now,
      )

      expect do
        instance.track_billing_events
      end.to_not(change { SpReturnLog.count }.from(1))
    end

    context 'with an IAL 1 event' do
      let(:ial_context) { IalContext.new(ial: 1, service_provider: current_sp) }
      let(:asserted_ial_acr) { Saml::Idp::Constants::IAL_AUTH_ONLY_ACR }
      let(:asserted_aal_acr) { Saml::Idp::Constants::DEFAULT_AAL_AUTHN_CONTEXT_CLASSREF }

      it 'does not log profile attributes on the sp_return_log' do
        expect { instance.track_billing_events }.to(change { SpReturnLog.count }.by(1))

        sp_return_log = SpReturnLog.last
        aggregate_failures do
          expect(sp_return_log.profile_id).to be_nil
          expect(sp_return_log.profile_verified_at).to be_nil
          expect(sp_return_log.profile_requested_issuer).to be_nil
          expect(sp_return_log.profile_idv_level).to be_nil
        end
      end

      it 'logs ial and aal acr values' do
        expect { instance.track_billing_events }.to(change { SpReturnLog.count }.by(1))

        sp_return_log = SpReturnLog.last
        aggregate_failures do
          expect(sp_return_log.asserted_ial_acr).to eq(asserted_ial_acr)
          expect(sp_return_log.asserted_aal_acr).to eq(asserted_aal_acr)
        end
      end
    end

    context 'with an IAL 2 event' do
      let(:ial_context) { IalContext.new(ial: 2, service_provider: current_sp) }

      it 'logs return details on the sp_return_log' do
        expect { instance.track_billing_events }.to(change { SpReturnLog.count }.by(1))

        sp_return_log = SpReturnLog.last
        aggregate_failures do
          expect(sp_return_log.profile_id).to eq(active_profile.id)
          expect(sp_return_log.profile_verified_at).to eq(active_profile.verified_at)
          expect(sp_return_log.profile_requested_issuer)
            .to eq(active_profile.initiating_service_provider_issuer)
          expect(sp_return_log.profile_requested_service_provider)
            .to eq(active_profile.initiating_service_provider)
          expect(sp_return_log.profile_idv_level).to eq(active_profile.idv_level.to_i)
          expect(sp_return_log.asserted_ial_acr).to eq(asserted_ial_acr)
          expect(sp_return_log.asserted_aal_acr).to eq(asserted_aal_acr)
        end
      end

      context 'without an active profile' do
        let(:current_user) { create(:user) }
        let(:active_profile) { nil }

        it 'logs an IAL1 return' do
          expect { instance.track_billing_events }.to(change { SpReturnLog.count }.by(1))

          expect(SpReturnLog.last.ial).to eq(1)
        end

        it 'does not log profile attributes' do
          instance.track_billing_events

          sp_return_log = SpReturnLog.last
          aggregate_failures do
            expect(sp_return_log.profile_id).to be_nil
            expect(sp_return_log.profile_verified_at).to be_nil
            expect(sp_return_log.profile_requested_issuer).to be_nil
            expect(sp_return_log.profile_requested_service_provider).to be_nil
          end
        end
      end
    end

    context 'for a token-exchange actor' do
      let(:identity_authorization_code) { SecureRandom.uuid }
      let(:current_sp) { create(:service_provider) }

      before do
        allow(IdentityConfig.store).to receive(:token_exchange_enabled).and_return(true)
        allow(IdentityConfig.store).to receive(:token_exchange_allowed_actor_issuers)
          .and_return([current_sp.issuer])
      end

      it 'stores the actor return-log id under the authorization code' do
        instance.track_billing_events

        handoff = TokenExchange::ActorHandoff.load(identity_authorization_code)
        expect(handoff.actor_return_log_id).to eq(SpReturnLog.last.id)
        expect(SpReturnLog.last).to be_billable
      end

      context 'when the authorization named a resource' do
        let(:resource) { 'https://passport.gov' }

        it 'stores the resource under the authorization code' do
          instance.track_billing_events(resource:)

          handoff = TokenExchange::ActorHandoff.load(identity_authorization_code)
          expect(handoff.resource).to eq(resource)
        end
      end

      it 'links each authorization code to its own handoff row' do
        instance.track_billing_events
        second_code = SecureRandom.uuid
        second_instance = instance.class.new(
          **instance.to_h.merge(
            request_id: SecureRandom.hex,
            identity_authorization_code: second_code,
          ),
        )

        second_instance.track_billing_events

        expect(SpReturnLog.last).to_not be_billable
        handoff = TokenExchange::ActorHandoff.load(second_code)
        expect(handoff.actor_return_log_id).to eq(SpReturnLog.last.id)
      end
    end

    context 'for a key-bound client' do
      let(:identity_authorization_code) { SecureRandom.uuid }
      let(:authorization_dpop_jkt) { SecureRandom.urlsafe_base64(32) }

      before do
        allow(current_sp).to receive(:dpop_required?).and_return(true)
      end

      it 'stores the key thumbprint under the code with no return-log id' do
        instance.track_billing_events

        handoff = TokenExchange::ActorHandoff.load(identity_authorization_code)
        expect(handoff.dpop_jkt).to eq(authorization_dpop_jkt)
        expect(handoff.actor_return_log_id).to be_nil
      end

      context 'when the client is also a token-exchange actor' do
        let(:current_sp) { create(:service_provider) }

        before do
          allow(IdentityConfig.store).to receive(:token_exchange_enabled).and_return(true)
          allow(IdentityConfig.store).to receive(:token_exchange_allowed_actor_issuers)
            .and_return([current_sp.issuer])
        end

        it 'stores the return-log id and the key thumbprint together' do
          instance.track_billing_events

          handoff = TokenExchange::ActorHandoff.load(identity_authorization_code)
          expect(handoff.actor_return_log_id).to eq(SpReturnLog.last.id)
          expect(handoff.dpop_jkt).to eq(authorization_dpop_jkt)
        end
      end
    end

    context 'for a client that is neither a token-exchange actor nor key-bound' do
      let(:identity_authorization_code) { SecureRandom.uuid }

      it 'stores no hand-off record under the authorization code' do
        instance.track_billing_events

        expect(TokenExchange::ActorHandoff.load(identity_authorization_code)).to be_nil
      end
    end
  end
end
