require 'rails_helper'

RSpec.describe 'VA verification routes and removal', type: :request do
  let(:user) do
    create(
      :user, :fully_registered, with: { phone: '+1 202-555-1212' },
                                password: RequestHelper::VALID_PASSWORD
    )
  end
  let(:analytics) { FakeAnalytics.new }
  let(:enabled) { true }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_enabled).and_return(enabled)
    allow_any_instance_of(ApplicationController).to receive(:analytics).and_return(analytics)
  end

  def perform(action)
    case action
    when :start
      post account_veteran_status_path, params: { veteran_status: { retrieve_consent: '1' } }
    when :show then get account_veteran_status_revoke_path
    when :remove then delete account_veteran_status_path
    end
  end

  def with_csrf
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  %i[start show remove].each do |action|
    context "#{action} gates" do
      it 'requires sign-in and two-factor authentication' do
        perform(action)
        expect(response).to redirect_to(root_url)
        post new_user_session_path, params: { user: { email: user.email, password: user.password } }
        perform(action)
        expect(response).to redirect_to(user_two_factor_authentication_url)
      end

      it 'blocks suspended accounts' do
        sign_in_user(user)
        user.update!(suspended_at: Time.zone.now)
        perform(action)
        expect(response).to redirect_to(user_please_call_url)
      end

      it 'honors a required password change' do
        sign_in_user(user)
        allow_any_instance_of(ApplicationController).to receive(:session)
          .and_wrap_original do |original|
            original.call.tap { |session| session[:redirect_to_change_password] = true }
          end
        perform(action)
        expect(response).to redirect_to(manage_password_url)
      end

      context 'with the feature off' do
        let(:enabled) { false }

        it '404s before CSRF or feature work' do
          with_csrf { perform(action) }
          expect(response).to have_http_status(:not_found)
          expect(UserConsentVeteranStatus.where(user:)).to be_empty
          expect(analytics.events).to be_empty
        end
      end
    end
  end

  it 'starts OAuth at the existing card POST route without a profile PII cache' do
    sign_in_user(user)
    create(:profile, :active, user:, verified_at: 1.day.ago)
    perform(:start)
    expect(URI.parse(response.location).path).to eq('/test/va_oauth/authorize')
    expect(VeteranStatusResult.where(user:)).to be_empty
  end

  it 'requires CSRF protection before granting retrieve consent' do
    sign_in_user(user)
    create(:profile, :active, user:)
    with_csrf { perform(:start) }
    expect(response).to redirect_to(new_user_session_url)
    expect(UserConsentVeteranStatus.where(user:)).to be_empty
  end

  context 'removal without a profile, cached PII or rate-limit capacity' do
    before do
      sign_in_user(user)
      create(:user_consent_veteran_status, user:)
      create(:user_consent_veteran_status, :share, user:)
      create(:veteran_status_result, user:)
      create(:veteran_service_history_result, user:)
      RateLimiter.new(user:, rate_limit_type: :veteran_status_check).increment_to_limited!
      expect(VeteranStatus::StoredVerification).not_to receive(:new)
      expect(Pii::Cacher).not_to receive(:new)
    end

    it 'shows static confirmation without reading or changing stored data' do
      expect(VeteranStatusResult).not_to receive(:find_by)
      expect(VeteranServiceHistoryResult).not_to receive(:find_by)
      expect { perform(:show) }.not_to change { UserConsentVeteranStatus.active.where(user:).count }
      expect(response).to have_http_status(:ok)
      expect(analytics).not_to have_logged_event(:veteran_status_retrieve_consent_revoked)
    end

    it 'removes both result types, even corrupt data, and keeps revoked audit rows' do
      other_history = create(:veteran_service_history_result)
      VeteranStatusResult.find_by(user:).update_column(:encrypted_result, 'synthetic corrupt data')
      VeteranServiceHistoryResult.find_by(user:).update_column(
        :encrypted_result,
        'synthetic corrupt data',
      )
      2.times { perform(:remove) }
      expect(response).to redirect_to(account_url)
      expect(VeteranStatusResult.where(user:)).to be_empty
      expect(VeteranServiceHistoryResult.where(user:)).to be_empty
      expect(UserConsentVeteranStatus.where(user:).pluck(:is_revoked)).to eq([true, true])
      expect(other_history.reload).to be_present
      expect(analytics).to have_logged_event(:veteran_status_retrieve_consent_revoked, {})
    end

    it 'rejects removal without a CSRF token' do
      with_csrf { perform(:remove) }
      expect(response).to redirect_to(new_user_session_url)
      expect(VeteranServiceHistoryResult.exists?(user_id: user.id)).to eq(true)
      expect(analytics).not_to have_logged_event(:veteran_status_retrieve_consent_revoked)
    end

    it 'accepts the genuine confirmation form with CSRF protection' do
      with_csrf do
        perform(:show)
        form = Nokogiri::HTML(response.body).at_css("form[action='#{account_veteran_status_path}']")
        token = form.at_css('input[name=authenticity_token]')['value']
        post account_veteran_status_path, params: { _method: 'delete', authenticity_token: token }
      end
      expect(response).to redirect_to(account_url)
      expect(VeteranServiceHistoryResult.where(user:)).to be_empty
    end

    it 'does not emit success when removal fails' do
      allow_any_instance_of(VeteranStatus::RevokeRetrieval).to receive(:call)
        .and_raise(ActiveRecord::Deadlocked)
      expect { perform(:remove) }.to raise_error(ActiveRecord::Deadlocked)
      expect(flash[:success]).to be_nil
      expect(analytics).not_to have_logged_event(:veteran_status_retrieve_consent_revoked)
    end
  end

  it 'does no feature queries and renders no card when disabled' do
    sign_in_user(user)
    create(:profile, :active, user:)
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_enabled).and_return(false)
    queries = []
    subscription = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      queries << payload[:sql] if payload[:sql].match?(/veteran_(status|service_history)/)
    end
    get account_path
    expect(response).to have_http_status(:ok)
    expect(queries).to be_empty
    expect(response.body).not_to include(t('account.veteran_status.heading'))
    expect(response.headers['Cache-Control']).to include('no-store')
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
  end
end
