require 'rails_helper'

RSpec.describe VeteranStatus::VerificationRetrieval do
  let(:user) { create(:user) }
  let(:analytics) { FakeAnalytics.new }
  let(:scenarios) { VeteranStatus::Mock::VaScenarios }
  let(:checked_at) { Time.zone.parse('2026-12-10T12:00:00Z') }
  let(:oauth_client) { VeteranStatus::Mock::OauthMockClient.new }
  let(:verification_client) do
    VeteranStatus::Mock::VerificationMockClient.new(clock: -> { checked_at })
  end
  let(:authorization_request) { VeteranStatus::OauthAuthorizationRequest.generate }
  let(:state) { authorization_request.state }
  let(:code) { scenarios.code_for('found') }
  let(:error) { nil }

  subject(:retrieval) do
    described_class.new(user:, analytics:, oauth_client:, verification_client:)
  end

  def call
    retrieval.call(authorization_request:, state:, code:, error:)
  end

  def logged_events
    analytics.events[:veteran_status_service_history_retrieved] || []
  end

  before do
    stub_request(:any, /.*/).to_raise('no request should be made')
    allow(oauth_client).to receive(:revoke).and_call_original
    UserConsentVeteranStatus.grant_retrieve!(user:)
  end

  context 'when VA returns a service history' do
    it 'is retrieved with the result' do
      result = call

      expect(result).to be_success
      expect(result.status).to eq(:retrieved)
      expect(result.service_history_result).to be_found
      expect(result.service_history_result.checked_at).to eq(checked_at)
      expect(result.error_reason).to be_nil
    end

    it 'revokes the access token after the fetch' do
      call

      expect(oauth_client).to have_received(:revoke)
        .with(access_token: scenarios.token_for('found')).once
    end

    it 'logs one event with the outcome and nothing from the service history' do
      call

      expect(logged_events).to eq([{ success: true, outcome: 'found' }])
    end
  end

  context 'when disability rating is disabled (the default)' do
    it 'fetches and stores only status/history, with no rating client or writer dependency' do
      expect(verification_client).not_to receive(:disability_rating)
      expect(VeteranDisabilityRatingResult).not_to receive(:find_by)
      expect(VeteranDisabilityRatingResult).not_to receive(:record!)

      result = call

      expect(result).to be_success
      expect(result.disability_rating_result).to be_nil
      expect(user.reload.veteran_status_result).to be_present
      expect(user.veteran_service_history_result).to be_present
      expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
      expect(oauth_client).to have_received(:revoke).once
    end

    it 'ignores rating endpoint errors and preserves an existing rating without decrypting it' do
      rating = create(:veteran_disability_rating_result, user:, checked_at: checked_at + 1.day)
      rating.update_column(:encrypted_result, 'synthetic corrupt ciphertext')
      attributes = rating.attributes
      expect_any_instance_of(VeteranDisabilityRatingResult).not_to receive(:result)
      expect(verification_client).not_to receive(:disability_rating)

      result = retrieval.call(
        authorization_request:, state:, code: scenarios.code_for('disability_rating_error'), error:,
      )

      expect(result).to be_success
      expect(rating.reload.attributes).to eq(attributes)
      expect(oauth_client).to have_received(:revoke).once
    end
  end

  context 'when VA has no service history on record' do
    let(:code) { scenarios.code_for('no_service_history') }

    it 'is retrieved as found with no episodes' do
      result = call

      expect(result).to be_success
      expect(result.service_history_result.episodes).to eq([])
      expect(logged_events).to eq([{ success: true, outcome: 'found' }])
    end
  end

  context 'when VA cannot identify the veteran' do
    let(:code) { scenarios.code_for('not_identifiable') }

    it 'is retrieved as not_found' do
      result = call

      expect(result).to be_success
      expect(result.service_history_result.status).to eq(:not_found)
      expect(logged_events).to eq([{ success: true, outcome: 'not_found' }])
    end
  end

  context 'when the service history request fails' do
    let(:code) { scenarios.code_for('service_history_error') }

    it 'fails with the reason and still revokes the token' do
      result = call

      expect(result).not_to be_success
      expect(result.status).to eq(:failed)
      expect(result.error_reason).to eq('server_error')
      expect(oauth_client).to have_received(:revoke).once
      expect(logged_events).to eq(
        [{ success: false, outcome: 'error', error_reason: 'server_error' }],
      )
    end
  end

  context 'when disability rating is enabled' do
    before do
      allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
        .and_return(true)
    end

    context 'when VA returns a disability rating' do
      it 'is retrieved and stored with the same token and attempt' do
        result = call

        expect(result).to be_success
        expect(result.disability_rating_result.combined_rating).to eq(70)
        expect(result.disability_rating_result.checked_at).to eq(checked_at)
        record = VeteranDisabilityRatingResult.find_by!(user:)
        expect(record.result.combined_rating).to eq(70)
        expect(record.checked_at).to eq(user.reload.veteran_status_result.checked_at)
      end

      it 'logs the rating outcome but nothing about the rating itself' do
        call

        expect(logged_events).to eq(
          [{ success: true, outcome: 'found', disability_rating_outcome: 'found' }],
        )
        expect(logged_events.to_s).not_to include('70')
      end
    end

    context 'when VA has no disability rating on record' do
      let(:code) { scenarios.code_for('no_disability_rating') }

      it 'logs found, so the event does not reveal whether a rating exists' do
        expect(call).to be_success
        expect(logged_events).to eq(
          [{ success: true, outcome: 'found', disability_rating_outcome: 'found' }],
        )
      end
    end

    context 'when VA cannot identify the veteran for the disability rating' do
      let(:code) { scenarios.code_for('not_identifiable') }

      it 'stores a not_found rating snapshot' do
        expect(call).to be_success
        expect(VeteranDisabilityRatingResult.find_by!(user:).result.status).to eq(:not_found)
        expect(logged_events).to eq(
          [{ success: true, outcome: 'not_found', disability_rating_outcome: 'not_found' }],
        )
      end
    end

    context 'when the disability rating request fails' do
      before do
        allow(verification_client).to receive(:disability_rating).and_return(
          VeteranStatus::DisabilityRatingResult.error(reason: 'server_error', checked_at:),
        )
      end

      it 'fails the whole refresh, stores nothing and still revokes the token' do
        previous_status = create(:veteran_status_result, user:, checked_at: checked_at - 1.day)
        attributes = previous_status.attributes

        result = call

        expect(result).not_to be_success
        expect(result.error_reason).to eq('server_error')
        expect(previous_status.reload.attributes).to eq(attributes)
        expect(VeteranServiceHistoryResult.where(user:)).to be_empty
        expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
        expect(oauth_client).to have_received(:revoke).once
        expect(logged_events).to eq(
          [{ success: false, outcome: 'error', error_reason: 'server_error' }],
        )
      end
    end

    context 'when the disability rating response is missing the rating field' do
      before do
        allow(verification_client).to receive(:disability_rating).and_return(
          VeteranStatus::DisabilityRatingResult.from_response_body(
            { 'data' => { 'attributes' => {} } }, checked_at:
          ),
        )
      end

      it 'preserves the previous snapshot and still revokes the token' do
        previous = {
          status: create(:veteran_status_result, user:, checked_at: checked_at - 1.day),
          history: create(:veteran_service_history_result, user:, checked_at: checked_at - 1.day),
          rating: create(:veteran_disability_rating_result, user:, checked_at: checked_at - 1.day),
        }
        old_attributes = previous.transform_values(&:attributes)

        result = call

        expect(result).not_to be_success
        expect(result.stored).to eq(false)
        expect(result.error_reason).to eq('unexpected_response')
        expect(previous.transform_values { |row| row.reload.attributes }).to eq(old_attributes)
        expect(oauth_client).to have_received(:revoke)
          .with(access_token: scenarios.token_for('found')).once
        expect(logged_events).to eq(
          [{ success: false, outcome: 'error', error_reason: 'unexpected_response' }],
        )
      end
    end

    context 'when the disability rating client raises' do
      before do
        allow(verification_client).to receive(:disability_rating).and_raise(StandardError, 'boom')
      end

      it 'fails with unexpected_error and still revokes the token' do
        expect(call.error_reason).to eq('unexpected_error')
        expect(oauth_client).to have_received(:revoke).once
        expect(VeteranStatusResult.where(user:)).to be_empty
      end
    end
  end

  context 'when the service history client raises' do
    before do
      allow(verification_client).to receive(:service_history).and_raise(StandardError, 'boom')
    end

    it 'fails with unexpected_error and still revokes the token' do
      result = call

      expect(result.error_reason).to eq('unexpected_error')
      expect(oauth_client).to have_received(:revoke).once
      expect(logged_events.size).to eq(1)
    end
  end

  {
    'missing_scope' => 'insufficient_scope',
    'invalid_id_token' => 'invalid_id_token',
    'token_error' => 'server_error',
  }.each do |scenario, reason|
    context "when the token exchange fails (#{scenario})" do
      let(:code) { scenarios.code_for(scenario) }

      it "fails with #{reason} without fetching" do
        allow(verification_client).to receive(:service_history)

        result = call

        expect(result.status).to eq(:failed)
        expect(result.error_reason).to eq(reason)
        expect(verification_client).not_to have_received(:service_history)
        expect(logged_events).to eq([{ success: false, outcome: 'error', error_reason: reason }])
      end
    end
  end

  context 'when the user denied sharing at VA' do
    let(:code) { nil }
    let(:error) { 'access_denied' }

    it 'is denied without exchanging a code' do
      allow(oauth_client).to receive(:exchange_code)

      result = call

      expect(result.status).to eq(:denied)
      expect(result.error_reason).to eq('access_denied')
      expect(oauth_client).not_to have_received(:exchange_code)
      expect(logged_events).to eq(
        [{ success: false, outcome: 'denied', error_reason: 'access_denied' }],
      )
    end
  end

  context 'when VA returns another error' do
    let(:code) { nil }
    let(:error) { 'server_error' }

    it 'fails with authorization_error, never echoing the error value' do
      result = call

      expect(result.status).to eq(:failed)
      expect(result.error_reason).to eq('authorization_error')
    end
  end

  context 'when there is no authorization request in the session' do
    let(:authorization_request) { nil }
    let(:state) { 'anything' }

    it 'fails with missing_authorization_request without exchanging a code' do
      allow(oauth_client).to receive(:exchange_code)

      result = call

      expect(result.error_reason).to eq('missing_authorization_request')
      expect(oauth_client).not_to have_received(:exchange_code)
    end
  end

  context 'when the state does not match' do
    let(:state) { 'another-state' }

    it 'fails with state_mismatch without exchanging a code' do
      allow(oauth_client).to receive(:exchange_code)

      result = call

      expect(result.error_reason).to eq('state_mismatch')
      expect(oauth_client).not_to have_received(:exchange_code)
    end

    it 'checks the state before reading a VA error, so a forged denial is a mismatch' do
      result = retrieval.call(
        authorization_request:,
        state: 'forged',
        code: nil,
        error: 'access_denied',
      )

      expect(result.error_reason).to eq('state_mismatch')
    end
  end

  context 'when the retrieve consent was revoked while the user was at VA' do
    before { VeteranStatus::RevokeRetrieval.new(user:).call }

    it 'fails with consent_required without exchanging the code' do
      allow(oauth_client).to receive(:exchange_code)

      result = call

      expect(result.error_reason).to eq('consent_required')
      expect(oauth_client).not_to have_received(:exchange_code)
    end
  end

  context 'when the retrieve consent has expired' do
    before do
      travel(UserConsentVeteranStatus.consent_expiration + 1.day)
    end

    it 'fails with consent_required' do
      expect(call.error_reason).to eq('consent_required')
    end
  end

  context 'when the stored authorization request had expired' do
    it 'fails with authorization_request_expired without exchanging the code' do
      allow(oauth_client).to receive(:exchange_code)

      result = retrieval.call(authorization_request: nil, state:, code:, error:, expired: true)

      expect(result.error_reason).to eq('authorization_request_expired')
      expect(oauth_client).not_to have_received(:exchange_code)
    end
  end

  context 'when the token exchange raises' do
    before { allow(oauth_client).to receive(:exchange_code).and_raise(NoMethodError) }

    it 'fails with unexpected_error and logs exactly once' do
      result = call

      expect(result.error_reason).to eq('unexpected_error')
      expect(logged_events).to eq(
        [{ success: false, outcome: 'error', error_reason: 'unexpected_error' }],
      )
    end
  end

  context 'when the code is missing' do
    let(:code) { '' }

    it 'fails with missing_code without exchanging' do
      allow(oauth_client).to receive(:exchange_code)

      result = call

      expect(result.error_reason).to eq('missing_code')
      expect(oauth_client).not_to have_received(:exchange_code)
    end
  end

  describe 'persisting the snapshot' do
    it 'stores normalized history and reports storage, not just retrieval' do
      result = call
      record = VeteranServiceHistoryResult.find_by!(user:)

      expect(result.stored).to eq(true)
      expect(record.result.to_payload).to eq(result.service_history_result.to_payload)
      expect(record.checked_at).to eq(checked_at)
      expect(record.source).to eq(VeteranStatus::ServiceHistoryResult::SOURCE)
    end

    %w[no_service_history not_identifiable].each do |scenario|
      it "stores the #{scenario} snapshot" do
        result = retrieval.call(
          authorization_request:, state:, code: scenarios.code_for(scenario), error: nil,
        )

        expect(result).to be_success
        expect(result.stored).to eq(true)
        expect(VeteranServiceHistoryResult.find_by!(user:).result.status)
          .to eq(result.service_history_result.status)
      end
    end

    it 'does not store after consent is revoked during the VA request' do
      allow(verification_client).to receive(:service_history)
        .and_wrap_original do |original, **kwargs|
          original.call(**kwargs).tap { VeteranStatus::RevokeRetrieval.new(user:).call }
        end

      result = call

      expect(result).not_to be_success
      expect(result.stored).to eq(false)
      expect(result.error_reason).to eq('consent_required')
      expect(VeteranServiceHistoryResult.where(user:)).to be_empty
      expect(oauth_client).to have_received(:revoke).once
    end

    it 'fails without overwriting a newer stored snapshot' do
      newer = create(
        :veteran_service_history_result, :not_found, user:, checked_at: checked_at + 1.day
      )
      attributes = newer.attributes

      result = call

      expect(result).not_to be_success
      expect(result.stored).to eq(false)
      expect(result.error_reason).to eq('newer_result_kept')
      expect(newer.reload.attributes).to eq(attributes)
      expect(oauth_client).to have_received(:revoke).once
    end

    it 'does not claim a different same-time snapshot was stored' do
      create(:veteran_service_history_result, :not_found, user:, checked_at:)

      expect(call).not_to be_success
    end

    it 'revokes the token and emits one failure if persistence raises' do
      allow(VeteranServiceHistoryResult).to receive(:record!).and_raise(ActiveRecord::StatementInvalid)

      expect(call.error_reason).to eq('unexpected_error')
      expect(oauth_client).to have_received(:revoke).once
      expect(logged_events.size).to eq(1)
      expect(logged_events.first).to include(success: false)
    end

    it 'keeps a previous snapshot when the VA request fails' do
      previous = create(:veteran_service_history_result, user:)
      attributes = previous.attributes

      retrieval.call(
        authorization_request:,
        state:,
        code: scenarios.code_for('service_history_error'),
        error: nil,
      )

      expect(previous.reload.attributes).to eq(attributes)
    end
  end

  describe 'one status and history refresh' do
    it 'stores status and history from the same token and attempt' do
      result = call

      expect(result.confirmation_result).to be_confirmed
      expect(user.reload.veteran_status_result.source)
        .to eq(VeteranStatus::LighthouseVerificationClient::STATUS_SOURCE)
      expect(user.veteran_status_result.checked_at)
        .to eq(user.veteran_service_history_result.checked_at)
    end

    %w[status_error service_history_error].each do |scenario|
      it "preserves the previous pair when #{scenario} occurs" do
        previous_status = create(:veteran_status_result, user:, checked_at: checked_at - 1.day)
        previous_history = create(
          :veteran_service_history_result,
          user:,
          checked_at: checked_at - 1.day,
        )
        status_attributes = previous_status.attributes
        history_attributes = previous_history.attributes

        result = retrieval.call(
          authorization_request:, state:, code: scenarios.code_for(scenario), error: nil,
        )

        expect(result).not_to be_success
        expect(previous_status.reload.attributes).to eq(status_attributes)
        expect(previous_history.reload.attributes).to eq(history_attributes)
        expect(oauth_client).to have_received(:revoke).once
        expect(logged_events.size).to eq(1)
      end
    end

    it 'does not retain a status write when history persistence fails' do
      allow(VeteranServiceHistoryResult).to receive(:record!).and_raise(ActiveRecord::StatementInvalid)

      expect(call).not_to be_success
      expect(VeteranStatusResult.where(user:)).to be_empty
      expect(oauth_client).to have_received(:revoke).once
    end
  end

  context 'with the default clients' do
    subject(:retrieval) { described_class.new(user:, analytics:) }

    it 'uses the client factory' do
      allow(IdentityConfig.store).to receive(:va_lighthouse_verification_mock_enabled)
        .and_return(true)

      expect(call.service_history_result).to be_found
    end
  end

  it 'lists every error reason it can return' do
    expect(described_class::ERROR_REASONS).to include(
      'access_denied', 'authorization_error', 'missing_authorization_request',
      'authorization_request_expired', 'state_mismatch', 'consent_required', 'missing_code',
      'unexpected_error',
      *VeteranStatus::OauthTokenResult::ERROR_REASONS,
      *VeteranStatus::ServiceHistoryResult::ERROR_REASONS,
      *VeteranStatus::DisabilityRatingResult::ERROR_REASONS
    )
  end
end
