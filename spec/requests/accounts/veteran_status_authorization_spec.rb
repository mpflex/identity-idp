require 'rails_helper'

RSpec.describe 'Account veteran status VA authorization', type: :request do
  let(:user) do
    create(
      :user,
      :fully_registered,
      with: { phone: '+1 202-555-1212' },
      password: RequestHelper::VALID_PASSWORD,
    )
  end
  let(:analytics) { FakeAnalytics.new }
  let(:flag_enabled) { true }
  let(:mock_enabled) { true }
  let(:consent_params) { { veteran_status: { retrieve_consent: '1' } } }
  let(:scenarios) { VeteranStatus::Mock::VaScenarios }
  let(:session_key) { Accounts::VeteranStatusAuthorizationController::SESSION_KEY.to_s }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_enabled)
      .and_return(flag_enabled)
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_mock_enabled)
      .and_return(mock_enabled)
    allow_any_instance_of(ApplicationController).to receive(:analytics).and_return(analytics)
  end

  def rate_limiter
    RateLimiter.new(user:, rate_limit_type: :veteran_status_check)
  end

  def consents
    UserConsentVeteranStatus.where(user:)
  end

  def start(params = consent_params)
    post account_veteran_status_authorization_path, params:
  end

  def create_active_profile
    create(:profile, :active, user:, pii: Idp::Constants::MOCK_IDV_APPLICANT_WITH_PHONE)
  end

  def user_session
    session['warden.user.user.session']&.with_indifferent_access || {}
  end

  def stored_state
    user_session.dig(session_key, 'oauth_state')
  end

  # Starts the flow, then answers the mock VA page like a user would.
  def approve_at_mock_va(scenario)
    start
    follow_redirect!
    post test_va_oauth_authorize_path,
         params: { state: stored_state, scenario:, decision: 'approve' }
  end

  def retrieved_events
    analytics.events[:veteran_status_service_history_retrieved] || []
  end

  it 'serves the callback at the redirect URI path registered with VA' do
    expect(account_veteran_status_callback_path)
      .to eq(VeteranStatus::Mock::OauthMockClient::CALLBACK_PATH)
    expect(URI.parse(IdentityConfig.store.va_lighthouse_oauth_redirect_uri).path)
      .to eq(account_veteran_status_callback_path)
  end

  context 'when the feature flag is off' do
    let(:flag_enabled) { false }

    before do
      create_active_profile
      sign_in_user(user)
      analytics.events.clear
    end

    it 'renders not found for both routes, without consent or events' do
      start
      expect(response).to have_http_status(:not_found)

      get account_veteran_status_callback_path, params: { code: 'x', state: 'y' }
      expect(response).to have_http_status(:not_found)

      expect(consents).to be_empty
      expect(analytics.events).to be_empty
    end
  end

  context 'when not signed in' do
    it 'redirects to sign in' do
      start
      expect(response).to redirect_to(root_url)

      expect(consents).to be_empty
    end

    it 'sends a callback to sign in without saving the callback URL' do
      get account_veteran_status_callback_path, params: { code: 'x', state: 'y' }

      expect(response).to redirect_to(new_user_session_url)
      expect(flash[:info]).to eq(t('account.veteran_status.flash.va_session_expired'))
      expect(session.to_h.to_json).not_to include('veteran_status/callback')
    end
  end

  context 'when the session ends while the user is at VA' do
    before do
      create_active_profile
      sign_in_user(user)
    end

    it 'asks the user to sign in, then lands on the account page without replaying the code' do
      start
      follow_redirect!
      post test_va_oauth_authorize_path,
           params: { state: stored_state, scenario: 'found', decision: 'approve' }
      callback = response.location
      delete logout_path

      get callback
      expect(response).to redirect_to(new_user_session_url)

      sign_in_user(user)
      expect(response.location).not_to include('veteran_status/callback')
      expect(analytics.events[:veteran_status_service_history_retrieved]).to be_nil
    end
  end

  context 'when the user is suspended' do
    before do
      create_active_profile
      sign_in_user(user)
      user.update!(suspended_at: Time.zone.now)
      analytics.events.clear
    end

    it 'blocks starting and completing the VA flow' do
      expect(VeteranStatus::VaClientFactory).not_to receive(:oauth_client)

      start
      expect(response).to redirect_to(user_please_call_url)
      expect(user_session).not_to have_key(session_key)

      get account_veteran_status_callback_path, params: { code: 'x', state: 'y' }
      expect(response).to redirect_to(user_please_call_url)
      expect(consents).to be_empty
      expect(retrieved_events).to be_empty
    end
  end

  context 'when the user is not verified (IAL2 is required)' do
    before { sign_in_user(user) }

    it 'redirects to the account page without starting or completing the flow' do
      start
      expect(response).to redirect_to(account_url)
      expect(user_session).not_to have_key(session_key)

      get account_veteran_status_callback_path, params: { code: 'x', state: 'y' }
      expect(response).to redirect_to(account_url)

      expect(consents).to be_empty
      expect(retrieved_events).to be_empty
    end
  end

  context 'when signed in and verified' do
    before do
      create_active_profile
      sign_in_user(user)
      analytics.events.clear
    end

    describe 'POST /account/veteran_status/authorization' do
      it 'grants consent, counts an attempt and redirects to the VA authorization URL' do
        start

        expect(response).to redirect_to(test_va_oauth_authorize_path(state: stored_state))
        expect(stored_state).to be_present
        expect(consents.active.retrieve.count).to eq(1)
        expect(rate_limiter.attempts).to eq(1)
        expect(analytics).to have_logged_event(
          :veteran_status_retrieve_consent_granted, refreshed: false
        )
        expect(analytics).to have_logged_event(:veteran_status_va_authorization_started)
      end

      it 'does not require the PII to be unlocked, since nothing about the user is sent' do
        start

        expect(response).not_to redirect_to(capture_password_url)
      end

      it 'keeps the PKCE verifier and nonce in the session only' do
        start

        expect(response.location).not_to include(user_session.dig(session_key, 'code_verifier'))
        expect(response.location).not_to include(user_session.dig(session_key, 'nonce'))
      end

      it 'requires the consent checkbox' do
        start(veteran_status: { retrieve_consent: '0' })

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.consent_required'))
        expect(consents).to be_empty
        expect(rate_limiter.attempts).to eq(0)
        expect(user_session).not_to have_key(session_key)
      end

      context 'when rate limited' do
        before { rate_limiter.increment_to_limited! }

        it 'shows the rate limited message without starting' do
          start

          expect(response).to redirect_to(account_url)
          expect(flash[:error]).to eq(t('account.veteran_status.flash.rate_limited'))
          expect(consents).to be_empty
          expect(user_session).not_to have_key(session_key)
          expect(analytics).to have_logged_event(
            'Rate Limit Reached', limiter_type: :veteran_status_check
          )
        end
      end

      context 'when the VA client is not configured' do
        before do
          allow_any_instance_of(VeteranStatus::Mock::OauthMockClient)
            .to receive(:configured?).and_return(false)
        end

        it 'shows the generic error without redirecting to VA' do
          start

          expect(response).to redirect_to(account_url)
          expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
          expect(user_session).not_to have_key(session_key)
        end
      end

      context 'with the real client' do
        let(:mock_enabled) { false }

        it 'redirects to VA with PKCE and the registered redirect URI' do
          start

          location = URI.parse(response.location)
          query = Rack::Utils.parse_query(location.query)
          expect("#{location.scheme}://#{location.host}#{location.path}")
            .to eq("#{IdentityConfig.store.va_lighthouse_oauth_base_url}/authorization")
          expect(query['state']).to eq(stored_state)
          expect(query['redirect_uri']).to eq(IdentityConfig.store.va_lighthouse_oauth_redirect_uri)
          expect(query['code_challenge_method']).to eq('S256')
          expect(query['scope'].split)
            .to eq(%w[openid veteran_status.read service_history.read])
        end

        context 'when disability rating is enabled' do
          before do
            allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
              .and_return(true)
          end

          it 'also requests the required rating scope' do
            start

            query = Rack::Utils.parse_query(URI.parse(response.location).query)
            expect(query['scope'].split).to eq(
              %w[openid veteran_status.read service_history.read disability_rating_summary.read],
            )
          end
        end
      end
    end

    describe 'GET /account/veteran_status/callback' do
      it 'stores the service history after VA approval and redirects to the account page' do
        approve_at_mock_va('found')
        follow_redirect!

        expect(response).to redirect_to(account_url)
        expect(flash[:success]).to eq(t('account.veteran_status.flash.service_history_checked'))
        expect(retrieved_events).to eq([{ success: true, outcome: 'found' }])
        record = VeteranServiceHistoryResult.find_by!(user:)
        expect(record.result.episodes.map(&:branch_of_service)).to eq(['Army', 'Air Force'])
        expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
      end

      context 'when disability rating is enabled' do
        before do
          allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
            .and_return(true)
        end

        it 'stores the rating too and confirms all requested datasets in the success copy' do
          approve_at_mock_va('found')
          follow_redirect!

          expect(flash[:success])
            .to eq(t('account.veteran_status.flash.service_history_checked_with_disability_rating'))
          expect(retrieved_events).to eq(
            [{ success: true, outcome: 'found', disability_rating_outcome: 'found' }],
          )
          expect(user.reload.veteran_disability_rating_result.result.combined_rating).to eq(70)
          expect(user.veteran_status_result.checked_at)
            .to eq(user.veteran_service_history_result.checked_at)
          expect(user.veteran_status_result.checked_at)
            .to eq(user.veteran_disability_rating_result.checked_at)
        end
      end

      [false, true].each do |rating_enabled|
        context "with disability rating enabled=#{rating_enabled}" do
          before do
            allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
              .and_return(rating_enabled)
          end

          it 'rejects insufficient granted scopes on the callback without storing any dataset' do
            approve_at_mock_va('missing_scope')
            follow_redirect!

            expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
            expect(retrieved_events.last).to include(error_reason: 'insufficient_scope')
            expect(VeteranStatusResult.where(user:)).to be_empty
            expect(VeteranServiceHistoryResult.where(user:)).to be_empty
            expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
          end
        end
      end

      it 'uses the authorization request once' do
        approve_at_mock_va('found')
        callback = response.location
        follow_redirect!
        expect(user_session).not_to have_key(session_key)

        get callback

        expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
        expect(retrieved_events.last).to include(
          success: false, error_reason: 'missing_authorization_request',
        )
      end

      it 'treats VA not identifying the veteran as a checked result' do
        approve_at_mock_va('not_identifiable')
        follow_redirect!

        expect(flash[:success]).to eq(t('account.veteran_status.flash.service_history_checked'))
        expect(retrieved_events).to eq([{ success: true, outcome: 'not_found' }])
      end

      it 'shows the generic error when VA fails' do
        approve_at_mock_va('service_history_error')
        follow_redirect!

        expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
        expect(retrieved_events).to eq(
          [{ success: false, outcome: 'error', error_reason: 'server_error' }],
        )
      end

      it 'tells the user when they did not approve sharing at VA' do
        start
        follow_redirect!
        post test_va_oauth_authorize_path, params: { state: stored_state, decision: 'deny' }
        follow_redirect!

        expect(response).to redirect_to(account_url)
        expect(flash[:info]).to eq(t('account.veteran_status.flash.va_denied'))
        expect(retrieved_events).to eq(
          [{ success: false, outcome: 'denied', error_reason: 'access_denied' }],
        )
      end

      it 'rejects a callback whose state does not match, and drops the stored request' do
        start

        get account_veteran_status_callback_path,
            params: { code: scenarios.code_for('found'), state: 'forged-state' }

        expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
        expect(retrieved_events.last).to include(error_reason: 'state_mismatch')
        expect(user_session).not_to have_key(session_key)
      end

      it 'rejects a callback after the authorization request expires' do
        start
        state = stored_state
        travel(Accounts::VeteranStatusAuthorizationController::AUTHORIZATION_TTL + 1.second)

        get account_veteran_status_callback_path,
            params: { code: scenarios.code_for('found'), state: }

        expect(retrieved_events.last).to include(error_reason: 'authorization_request_expired')
      end

      it 'stops the retrieval when the user revoked consent while at VA' do
        start
        follow_redirect!
        post test_va_oauth_authorize_path,
             params: { state: stored_state, scenario: 'found', decision: 'approve' }
        callback = response.location
        VeteranStatus::RevokeRetrieval.new(user:).call

        get callback

        expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
        expect(retrieved_events.last).to include(error_reason: 'consent_required')
      end

      it 'treats array or hash parameters as missing' do
        start

        get account_veteran_status_callback_path,
            params: { state: [stored_state], code: { a: 'b' } }

        expect(retrieved_events.last).to include(error_reason: 'state_mismatch')
      end

      it 'reports other VA errors as authorization errors' do
        start

        get account_veteran_status_callback_path,
            params: { state: stored_state, error: 'server_error' }

        expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
        expect(retrieved_events.last).to include(error_reason: 'authorization_error')
      end

      it "rejects another user's pending request" do
        start
        state = stored_state
        allow_any_instance_of(User).to receive(:uuid).and_return('another-user-uuid')

        get account_veteran_status_callback_path,
            params: { code: scenarios.code_for('found'), state: }

        expect(retrieved_events.last).to include(error_reason: 'missing_authorization_request')
      end

      it 'is not rate limited itself, since the attempt was counted at the start' do
        start
        rate_limiter.increment_to_limited!
        follow_redirect!
        post test_va_oauth_authorize_path,
             params: { state: stored_state, scenario: 'found', decision: 'approve' }
        follow_redirect!

        expect(flash[:success]).to eq(t('account.veteran_status.flash.service_history_checked'))
      end

      it 'logs nothing from the service history, the code or the token' do
        approve_at_mock_va('found')
        follow_redirect!

        payload = analytics.events.to_json
        [scenarios.code_for('found'), scenarios.token_for('found'), 'Air Force', 'E06']
          .each { |value| expect(payload).not_to include(value) }
      end
    end
  end
end
