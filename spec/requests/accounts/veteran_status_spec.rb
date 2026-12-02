require 'rails_helper'

RSpec.describe 'Account veteran status check', type: :request do
  let(:trigger) { VeteranStatus::Mock::ConfirmationMockClient::CONFIRMED_LAST_NAME }
  let(:pii) { Idp::Constants::MOCK_IDV_APPLICANT_WITH_PHONE.merge(last_name: trigger) }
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
  let(:consent_params) { { veteran_status: { retrieve_consent: '1' } } }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_enabled)
      .and_return(flag_enabled)
    allow_any_instance_of(ApplicationController).to receive(:analytics).and_return(analytics)
  end

  def rate_limiter
    RateLimiter.new(user:, rate_limit_type: :veteran_status_check)
  end

  def consents
    UserConsentVeteranStatus.where(user:)
  end

  def submit(params = consent_params)
    post account_veteran_status_path, params:
  end

  def create_active_profile
    create(:profile, :active, user:, pii:)
  end

  def logged_event_names
    analytics.events.keys
  end

  def user_session_value(key)
    session['warden.user.user.session']&.with_indifferent_access&.[](key)
  end

  def sign_in_remembering_device
    post new_user_session_path, params: { user: { email: user.email, password: user.password } }
    get otp_send_path, params: { otp_delivery_selection_form: { otp_delivery_preference: 'sms' } }
    follow_redirect!
    post login_two_factor_path, params: {
      otp_delivery_preference: 'sms', code: user.reload.direct_otp, remember_device: 'true'
    }
  end

  def sign_in_with_remembered_device
    post new_user_session_path, params: { user: { email: user.email, password: user.password } }
    follow_redirect!
  end

  context 'when the feature flag is off' do
    let(:flag_enabled) { false }

    it 'renders not found without consent or events' do
      create_active_profile
      sign_in_user(user)
      analytics.events.clear

      submit

      expect(response).to have_http_status(:not_found)
      expect(consents).to be_empty
      expect(analytics.events).to be_empty
    end
  end

  context 'when not signed in' do
    it 'redirects to sign in without granting consent' do
      submit

      expect(response).to redirect_to(root_url)
      expect(consents).to be_empty
    end
  end

  context 'when the user is not verified' do
    before { sign_in_user(user) }

    it 'redirects to the account page without checking' do
      submit

      expect(response).to redirect_to(account_url)
      expect(flash[:error]).to be_nil
      expect(consents).to be_empty
      expect(analytics).not_to have_logged_event(:veteran_status_checked)
    end

    context 'with a password reset profile' do
      before { create(:profile, :verified, :password_reset, user:) }

      it 'redirects to reactivate account' do
        submit

        expect(response).to redirect_to(reactivate_account_url)
        expect(consents).to be_empty
      end
    end
  end

  context 'when the PII is not in the session' do
    before do
      sign_in_user(user)
      create_active_profile
    end

    it 'redirects to capture password, then back to the account page' do
      submit

      expect(response).to redirect_to(capture_password_url)
      expect(user_session_value(:stored_location)).to eq(account_url)
      expect(consents).to be_empty
      expect(rate_limiter.attempts).to eq(0)
      expect(analytics).not_to have_logged_event(:veteran_status_checked)

      post capture_password_path, params: { user: { password: RequestHelper::VALID_PASSWORD } }

      expect(response).to redirect_to(account_url)
      expect(session['warden.user.user.session'].with_indifferent_access)
        .not_to have_key(:stored_location)

      follow_redirect!

      expect(response).to have_http_status(:ok)
    end

    context 'when rate limited' do
      before { rate_limiter.increment_to_limited! }

      it 'shows the rate limited message instead of asking for the password' do
        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.rate_limited'))
        expect(user_session_value(:stored_location)).to be_nil
        expect(consents).to be_empty
      end
    end
  end

  context 'when the user is suspended' do
    before do
      create_active_profile
      sign_in_user(user)
      user.update!(suspended_at: Time.zone.now)
    end

    it 'redirects to the please call page without checking' do
      expect(VeteranStatus::Checker).not_to receive(:new)

      submit

      expect(response).to redirect_to(user_please_call_url)
      expect(consents).to be_empty
      expect(rate_limiter.attempts).to eq(0)
    end
  end

  context 'when a password change is required' do
    before do
      create_active_profile
      sign_in_user(user)
      allow_any_instance_of(Accounts::VeteranStatusController).to receive(:session)
        .and_wrap_original do |original|
          original.call.tap { |s| s[:redirect_to_change_password] = true }
        end
    end

    it 'redirects to the change password page without checking' do
      expect(VeteranStatus::Checker).not_to receive(:new)

      submit

      expect(response).to redirect_to(manage_password_url)
      expect(consents).to be_empty
      expect(rate_limiter.attempts).to eq(0)
    end
  end

  context 'when the PII is locked for a remembered device session' do
    before do
      create_active_profile
      sign_in_remembering_device
      delete logout_path
      travel((IdentityConfig.store.pii_lock_timeout_in_minutes + 1).minutes)
      sign_in_with_remembered_device
      analytics.events.clear
    end

    it 'sends the user through reauthentication without checking' do
      expect(VeteranStatus::Checker).not_to receive(:new)

      submit

      expect(response).to redirect_to(login_two_factor_options_path)
      expect(user_session_value(:stored_location)).to eq(account_url)
      expect(user_session_value(:context)).to eq('reauthentication')
      expect(consents).to be_empty
      expect(rate_limiter.attempts).to eq(0)
      expect(analytics).not_to have_logged_event(:veteran_status_checked)
    end

    context 'when rate limited' do
      before { rate_limiter.increment_to_limited! }

      it 'shows the rate limited message instead of reauthenticating' do
        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.rate_limited'))
      end
    end
  end

  context 'when the user is verified with PII in the session' do
    before do
      create_active_profile
      sign_in_user(user)
    end

    context 'without the consent checkbox' do
      it 'does not grant consent, check, or count an attempt' do
        expect(VeteranStatus::Checker).not_to receive(:new)

        submit({})

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.consent_required'))
        expect(consents).to be_empty
        expect(rate_limiter.attempts).to eq(0)
        expect(analytics).not_to have_logged_event(:veteran_status_checked)
        expect(analytics).not_to have_logged_event(:veteran_status_retrieve_consent_granted)
      end
    end

    context 'with the consent checkbox unchecked' do
      it 'does not grant consent, check, or count an attempt' do
        expect(VeteranStatus::Checker).not_to receive(:new)

        submit({ veteran_status: { retrieve_consent: '0' } })

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.consent_required'))
        expect(consents).to be_empty
        expect(rate_limiter.attempts).to eq(0)
      end
    end

    context 'when rate limited' do
      before { rate_limiter.increment_to_limited! }

      it 'logs the rate limit and does not check' do
        expect(VeteranStatus::Checker).not_to receive(:new)

        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.rate_limited'))
        expect(analytics).to have_logged_event(
          'Rate Limit Reached',
          limiter_type: :veteran_status_check,
        )
        expect(consents).to be_empty
        expect(analytics).not_to have_logged_event(:veteran_status_checked)
      end
    end

    context 'when VA confirms the veteran status' do
      it 'grants consent, stores the result, and shows the checked message' do
        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:success]).to eq(t('account.veteran_status.flash.checked'))
        expect(flash[:error]).to be_nil
        expect(consents.active.retrieve.count).to eq(1)
        expect(VeteranStatusResult.find_by(user:).status).to eq(:confirmed)
        expect(analytics).to have_logged_event(
          :veteran_status_retrieve_consent_granted,
          refreshed: false,
        )
        expect(analytics).to have_logged_event(
          :veteran_status_checked,
          hash_including(success: true, stored: true, outcome: 'va_result'),
        )
        expect(rate_limiter.attempts).to eq(1)
      end

      it 'refreshes the existing consent on a second submit' do
        submit
        analytics.events.clear

        submit

        expect(consents.count).to eq(1)
        expect(analytics).to have_logged_event(
          :veteran_status_retrieve_consent_granted,
          refreshed: true,
        )
        expect(rate_limiter.attempts).to eq(2)
      end
    end

    context 'when VA does not confirm the veteran status' do
      let(:trigger) { VeteranStatus::Mock::ConfirmationMockClient::NOT_TITLE_38_LAST_NAME }

      it 'stores the result and shows the same checked message' do
        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:success]).to eq(t('account.veteran_status.flash.checked'))
        expect(VeteranStatusResult.find_by(user:).status).to eq(:not_confirmed)
      end
    end

    context 'when the VA request fails' do
      let(:trigger) { VeteranStatus::Mock::ConfirmationMockClient::SERVER_ERROR_LAST_NAME }

      it 'stores nothing and shows the error message' do
        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
        expect(flash[:success]).to be_nil
        expect(VeteranStatusResult.find_by(user:)).to be_nil
        expect(analytics).to have_logged_event(
          :veteran_status_checked,
          hash_including(success: false, outcome: 'error', error_reason: 'server_error'),
        )
      end
    end

    context 'when consent is revoked during the VA request' do
      before do
        mock_client = VeteranStatus::Mock::ConfirmationMockClient.new
        allow(VeteranStatus::ConfirmationClientFactory).to receive(:build).and_return(mock_client)
        allow(mock_client).to receive(:confirm).and_wrap_original do |original, **kwargs|
          VeteranStatus::RevokeRetrieval.new(user: User.find(user.id)).call
          original.call(**kwargs)
        end
      end

      it 'stores nothing and shows the generic error message' do
        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.error'))
        expect(flash[:success]).to be_nil
        expect(VeteranStatusResult.find_by(user:)).to be_nil
        expect(consents.active).to be_empty
        expect(analytics).to have_logged_event(
          :veteran_status_checked,
          hash_including(success: false, stored: false),
        )
      end
    end

    context 'when storing the result fails' do
      before do
        allow(VeteranStatusResult).to receive(:record!).and_raise(ActiveRecord::Deadlocked)
      end

      # The exception is not rescued, so the request fails (a 500 in production). Consent was
      # already granted and the attempt already counted, so a retry uses up another attempt.
      it 'raises after granting consent and counting one attempt' do
        expect { submit }.to raise_error(ActiveRecord::Deadlocked)

        expect(consents.active.retrieve.count).to eq(1)
        expect(rate_limiter.attempts).to eq(1)
        expect(VeteranStatusResult.find_by(user:)).to be_nil
      end
    end

    context 'when submitting up to the rate limit' do
      it 'checks five times and blocks the sixth submit' do
        max_attempts = IdentityConfig.store.veteran_status_check_max_attempts
        expect(max_attempts).to eq(5)
        allow(VeteranStatus::Checker).to receive(:new).and_call_original

        max_attempts.times do
          submit
          expect(flash[:success]).to eq(t('account.veteran_status.flash.checked'))
        end
        expect(VeteranStatus::Checker).to have_received(:new).exactly(max_attempts).times

        expect(VeteranStatus::ConfirmationClientFactory).not_to receive(:build)
        submit

        expect(response).to redirect_to(account_url)
        expect(flash[:error]).to eq(t('account.veteran_status.flash.rate_limited'))
        expect(VeteranStatus::Checker).to have_received(:new).exactly(max_attempts).times
        expect(rate_limiter.attempts).to eq(max_attempts)
      end
    end

    describe 'leaking PII or status' do
      [
        VeteranStatus::Mock::ConfirmationMockClient::CONFIRMED_LAST_NAME,
        VeteranStatus::Mock::ConfirmationMockClient::NOT_TITLE_38_LAST_NAME,
      ].each do |last_name|
        context "with last name #{last_name}" do
          let(:trigger) { last_name }

          it 'keeps PII and status out of the flash, redirect, and events' do
            analytics.events.clear
            submit

            flash_text = flash.to_hash.values.join(' ')
            events_json = analytics.events.to_json
            [
              last_name,
              pii[:dob],
              pii[:address1],
              pii[:zipcode],
              'confirmed',
              'not_confirmed',
              'NOT_TITLE_38',
            ].each do |value|
              expect(flash_text).not_to include(value)
              expect(response.location).not_to include(value)
            end
            [last_name, pii[:dob], pii[:address1], 'not_confirmed', 'NOT_TITLE_38'].each do |value|
              expect(events_json).not_to include(value)
            end
            expect(events_json).not_to match(/"(status|veteran_status)":/)
          end
        end
      end
    end

    context 'with forgery protection enabled' do
      def with_forgery_protection
        original = ActionController::Base.allow_forgery_protection
        ActionController::Base.allow_forgery_protection = true
        yield
      ensure
        ActionController::Base.allow_forgery_protection = original
      end

      it 'does not grant consent without an authenticity token' do
        expect(VeteranStatus::Checker).not_to receive(:new)

        with_forgery_protection { submit }

        expect(response).to redirect_to(new_user_session_url)
        expect(flash[:error]).to eq(t('errors.general'))
        expect(analytics).to have_logged_event(
          'Invalid Authenticity Token',
          controller: 'accounts/veteran_status#create',
          user_signed_in: true,
        )
        expect(consents).to be_empty
        expect(VeteranStatusResult.find_by(user:)).to be_nil
      end
    end
  end
end
