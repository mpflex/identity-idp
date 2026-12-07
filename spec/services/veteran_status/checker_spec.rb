require 'rails_helper'

RSpec.describe VeteranStatus::Checker do
  subject(:checker) { described_class.new(user:, pii:, analytics:, client:, clock:) }

  let(:analytics) { FakeAnalytics.new }
  let(:user) { create(:user) }
  let!(:profile) { create(:profile, :active, user:) }
  let!(:consent) { create(:user_consent_veteran_status, user:) }
  let(:applicant) { Idp::Constants::MOCK_IDV_APPLICANT }
  let(:pii) { Pii::Attributes.new_from_hash(applicant) }
  let(:now) { Time.zone.now.change(usec: 0) }
  let(:clock) { -> { now } }
  let(:client) { instance_double(VeteranStatus::LighthouseConfirmationClient) }
  let(:source) { VeteranStatus::ConfirmationResult::SOURCE }
  let(:confirmed) { confirmed_at(now) }
  let(:not_confirmed) { not_confirmed_with('PERSON_NOT_FOUND') }
  let(:timeout) { VeteranStatus::ConfirmationResult.error(reason: 'timeout', checked_at: now) }
  # Every status and not-confirmed reason the checker could leak, in the forms they take.
  let(:status_values) do
    [
      'confirmed', 'not_confirmed', 'not confirmed',
      'PERSON_NOT_FOUND', 'NOT_TITLE_38', 'MORE_RESEARCH_REQUIRED', 'ERROR', 'UNRECOGNIZED'
    ]
  end
  # Word-bounded, for Rails logs where SQL names columns like confirmed_at.
  let(:status_pattern) { /(?<!\w)(#{status_values.map { Regexp.escape(_1) }.join('|')})(?!\w)/ }
  let(:mapped_params) do
    {
      first_name: 'FAKEY',
      last_name: 'MCFAKERSON',
      birth_date: Date.new(1938, 10, 6),
      street_address_line1: '1 FAKE RD',
      city: 'GREAT FALLS',
      state: 'MT',
      zip_code: '59010',
      country: 'USA',
    }
  end

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_enabled).and_return(true)
  end

  def confirmed_at(checked_at)
    VeteranStatus::ConfirmationResult.from_response_body(
      { 'veteran_status' => 'confirmed' }, checked_at:
    )
  end

  def not_confirmed_with(reason)
    VeteranStatus::ConfirmationResult.from_response_body(
      { 'veteran_status' => 'not confirmed', 'not_confirmed_reason' => reason },
      checked_at: now,
    )
  end

  def checked_events
    analytics.events[:veteran_status_checked]
  end

  def expect_no_status_logged
    json = analytics.events.to_json
    status_values.each { |value| expect(json).not_to include(value) }
  end

  it 'covers every storable reason in status_values' do
    expect(status_values).to include(*VeteranStatusResult::STORABLE_REASONS)
  end

  shared_examples 'a gate failure' do |error|
    it "returns #{error} without calling VA or storing anything" do
      expect(VeteranStatus::ConfirmationClientFactory).not_to receive(:build)
      expect(client).not_to receive(:confirm)
      expect(UserConsentVeteranStatus).not_to receive(:grant_retrieve!)

      result = checker.call

      expect(result.error).to eq(error)
      expect(result.confirmation_result).to be_nil
      expect(result.stored).to eq(false)
      expect(result.success?).to eq(false)
      expect(VeteranStatusResult.where(user_id: user.id)).to be_empty
      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: false,
        stored: false,
        error_details: { base: { error => true } },
      )
      # outcome is nil for a gate failure; FakeAnalytics drops nil values.
      expect(checked_events.first.keys).to contain_exactly(:success, :stored, :error_details)
      expect(checked_events.size).to eq(1)
    end
  end

  it 'does not define an unused list of gate errors' do
    expect(described_class.const_defined?(:ERRORS, false)).to eq(false)
  end

  context 'when the feature flag is off' do
    before do
      allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_enabled)
        .and_return(false)
    end

    it_behaves_like 'a gate failure', :disabled
  end

  context 'without an active profile' do
    let!(:profile) { nil }

    it_behaves_like 'a gate failure', :not_verified
  end

  context 'without consent' do
    let!(:consent) { nil }

    it_behaves_like 'a gate failure', :consent_required
  end

  context 'with revoked consent' do
    before { consent.revoke! }

    it_behaves_like 'a gate failure', :consent_required
  end

  context 'with expired consent' do
    before do
      consent.update!(created_at: (UserConsentVeteranStatus.consent_expiration + 1.day).ago)
    end

    it_behaves_like 'a gate failure', :consent_required
  end

  context 'with a missing date of birth' do
    let(:pii) { Pii::Attributes.new_from_hash(applicant.merge(dob: nil)) }

    it 'returns an error result without calling VA' do
      expect(VeteranStatus::ConfirmationClientFactory).not_to receive(:build)
      expect(client).not_to receive(:confirm)

      result = checker.call

      expect(result.confirmation_result.status).to eq(:error)
      expect(result.confirmation_result.reason).to eq(described_class::MISSING_FIELDS_REASON)
      expect(result.confirmation_result.checked_at).to eq(now)
      expect(result.stored).to eq(false)
      expect(result.error).to be_nil
      expect(result.success?).to eq(false)
      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: false,
        stored: false,
        outcome: 'error',
        error_reason: described_class::MISSING_FIELDS_REASON,
        source:,
        missing_fields: ['birth_date'],
      )
    end
  end

  context 'when VA confirms' do
    it 'sends exactly the mapped keywords and stores the result' do
      expect(client).to receive(:confirm).with(**mapped_params).and_return(confirmed)

      result = nil
      expect { result = checker.call }.to change { VeteranStatusResult.count }.by(1)

      expect(result.confirmation_result).to eq(confirmed)
      expect(result.stored).to eq(true)
      expect(result.error).to be_nil
      expect(result.success?).to eq(true)
      expect(VeteranStatusResult.find_by(user_id: user.id).status).to eq(:confirmed)
      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: true,
        stored: true,
        outcome: 'va_result',
        source:,
      )
      expect(checked_events.first).not_to have_key(:error_reason)
      expect(checked_events.first).not_to have_key(:error_details)
      expect_no_status_logged
    end
  end

  context 'when VA does not confirm' do
    it 'stores the result and succeeds without logging the status or reason' do
      allow(client).to receive(:confirm).and_return(not_confirmed)

      result = checker.call

      expect(result.stored).to eq(true)
      expect(result.success?).to eq(true)
      expect(VeteranStatusResult.find_by(user_id: user.id).reason).to eq('PERSON_NOT_FOUND')
      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: true,
        stored: true,
        outcome: 'va_result',
        source:,
      )
      expect_no_status_logged
    end
  end

  context 'with a name that has diacritics and an address line 2' do
    let(:pii) do
      Pii::Attributes.new_from_hash(
        applicant.merge(first_name: 'José', last_name: 'Müller', address2: 'Apt 2'),
      )
    end

    it 'sends the transliterated name and address line 2 to VA' do
      expect(client).to receive(:confirm).with(
        **mapped_params.merge(
          first_name: 'Jose', last_name: 'Muller',
          street_address_line2: 'Apt 2'
        ),
      ).and_return(confirmed)

      expect(checker.call.success?).to eq(true)
    end
  end

  context 'with a first name that has no Latin letters' do
    let(:pii) { Pii::Attributes.new_from_hash(applicant.merge(first_name: '李')) }

    it 'returns an error result without calling VA' do
      expect(VeteranStatus::ConfirmationClientFactory).not_to receive(:build)
      expect(client).not_to receive(:confirm)

      result = checker.call

      expect(result.confirmation_result.reason).to eq(described_class::MISSING_FIELDS_REASON)
      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: false,
        stored: false,
        outcome: 'error',
        error_reason: described_class::MISSING_FIELDS_REASON,
        source:,
        missing_fields: ['first_name'],
      )
      expect(analytics.events.to_json).not_to include('李')
    end
  end

  describe 'identical events for every VA status' do
    # confirmed, each not-confirmed reason, and an unrecognized reason (stored as UNRECOGNIZED).
    let(:all_results) do
      [
        confirmed,
        *VeteranStatus::ConfirmationResult::NOT_CONFIRMED_REASONS.map { not_confirmed_with(_1) },
        not_confirmed_with('SOMETHING_NEW'),
      ]
    end

    def event_for(confirmation_result, variant)
      VeteranStatusResult.where(user_id: user.id).delete_all
      unless UserConsentVeteranStatus.retrieve_granted?(user)
        create(:user_consent_veteran_status, user:)
      end
      create(:veteran_status_result, user:, checked_at: now + 1.hour) if variant == :newer_row
      event_analytics = FakeAnalytics.new
      allow(client).to receive(:confirm) do
        VeteranStatus::RevokeRetrieval.new(user:).call if variant == :consent_revoked
        confirmation_result
      end
      checker = described_class.new(user:, pii:, analytics: event_analytics, client:, clock:)
      if variant == :record_raises
        expect { checker.call }.to raise_error(ActiveRecord::Deadlocked)
      else
        checker.call
      end

      expect(event_analytics.events.to_json).not_to match(status_pattern)
      event_analytics.events[:veteran_status_checked].sole
    end

    it 'includes an unrecognized reason' do
      expect(all_results.last.reason).to eq(VeteranStatus::ConfirmationResult::UNRECOGNIZED_REASON)
    end

    {
      stored: { success: true, stored: true },
      newer_row: { success: false, stored: false },
      consent_revoked: {
        success: false, stored: false, error_details: { base: { consent_required: true } }
      },
      record_raises: { success: false, stored: false, error_details: { base: { internal: true } } },
    }.each do |variant, expected|
      it "logs the same event for every status when #{variant.to_s.tr('_', ' ')}" do
        if variant == :record_raises
          allow(VeteranStatusResult).to receive(:record!)
            .and_raise(ActiveRecord::Deadlocked, 'deadlock detected')
        end

        events = all_results.map { event_for(_1, variant) }

        expect(events.uniq.size).to eq(1)
        expect(events.first).to eq(expected.merge(outcome: 'va_result', source:))
      end
    end
  end

  context 'when VA returns an error' do
    let!(:existing) do
      create(:veteran_status_result, user:, checked_at: now - 1.day)
    end

    it 'does not store and leaves an earlier row untouched' do
      allow(client).to receive(:confirm).and_return(timeout)
      ciphertext = existing.reload.encrypted_result
      updated_at = existing.updated_at

      result = checker.call

      expect(result.stored).to eq(false)
      expect(result.success?).to eq(false)
      expect(result.error).to be_nil
      existing.reload
      expect(existing.encrypted_result).to eq(ciphertext)
      expect(existing.updated_at).to eq(updated_at)
      expect(existing.status).to eq(:confirmed)
      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: false,
        stored: false,
        outcome: 'error',
        error_reason: 'timeout',
        source:,
      )
      expect_no_status_logged
    end
  end

  context 'when the client raises an unexpected exception' do
    let(:message) { "boom for #{applicant[:first_name]}" }

    it 'returns an unexpected_error result without storing or logging the exception' do
      allow(client).to receive(:confirm).and_raise(RuntimeError, message)

      result = nil
      expect { result = checker.call }.not_to change { VeteranStatusResult.count }

      expect(result.confirmation_result.status).to eq(:error)
      expect(result.confirmation_result.reason).to eq(described_class::UNEXPECTED_ERROR_REASON)
      expect(described_class::UNEXPECTED_ERROR_REASON).to eq('unexpected_error')
      expect(result.confirmation_result.checked_at).to eq(now)
      expect(result.stored).to eq(false)
      expect(result.error).to be_nil
      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: false,
        stored: false,
        outcome: 'error',
        error_reason: 'unexpected_error',
        source:,
      )
      expect(checked_events.size).to eq(1)
      expect(analytics.events.to_json).not_to include(message)
      expect(analytics.events.to_json).not_to include('RuntimeError')
      expect(result.inspect).not_to include(message)
    end
  end

  context 'when recording raises' do
    it 'logs an internal error once and re-raises the original exception' do
      allow(client).to receive(:confirm).and_return(confirmed)
      error = ActiveRecord::Deadlocked.new('deadlock detected')
      allow(VeteranStatusResult).to receive(:record!).and_raise(error)

      expect { checker.call }.to raise_error(error)

      expect(analytics).to have_logged_event(
        :veteran_status_checked,
        success: false,
        stored: false,
        error_details: { base: { internal: true } },
        outcome: 'va_result',
        source:,
      )
      expect(checked_events.size).to eq(1)
      expect(analytics.events.to_json).not_to include('deadlock')
      expect_no_status_logged
    end
  end

  {
    'a gate check' => -> {
      allow(UserConsentVeteranStatus).to receive(:retrieve_granted?)
        .and_raise(ActiveRecord::ConnectionNotEstablished, 'db down')
    },
    'mapping the PII' => -> {
      allow(VeteranStatus::ConfirmationParams).to receive(:from_pii)
        .and_raise(ArgumentError, 'FAKEY MCFAKERSON')
    },
  }.each do |step, stub|
    context "when #{step} raises" do
      before { instance_exec(&stub) }

      it 'logs an internal error once, calls nothing, and re-raises the original exception' do
        expect(VeteranStatus::ConfirmationClientFactory).not_to receive(:build)
        expect(client).not_to receive(:confirm)
        expect(VeteranStatusResult).not_to receive(:record!)

        expect { checker.call }.to raise_error(StandardError)

        expect(analytics).to have_logged_event(
          :veteran_status_checked,
          success: false,
          stored: false,
          error_details: { base: { internal: true } },
        )
        expect(checked_events.size).to eq(1)
        expect(analytics.events.to_json).not_to include('db down', 'FAKEY')
      end
    end
  end

  describe 'stored' do
    context 'when a newer result already exists' do
      let!(:existing) do
        create(:veteran_status_result, :not_confirmed, user:, checked_at: now + 1.hour)
      end

      it 'keeps the newer row and reports stored false without an error' do
        allow(client).to receive(:confirm).and_return(confirmed)
        ciphertext = existing.reload.encrypted_result
        updated_at = existing.updated_at

        result = checker.call

        expect(result.stored).to eq(false)
        expect(result.error).to be_nil
        existing.reload
        expect(existing.encrypted_result).to eq(ciphertext)
        expect(existing.updated_at).to eq(updated_at)
        expect(existing.checked_at).to eq(now + 1.hour)
        expect(existing.status).to eq(:not_confirmed)
        expect(analytics).to have_logged_event(
          :veteran_status_checked,
          success: false,
          stored: false,
          outcome: 'va_result',
          source:,
        )
        expect(checked_events.first).not_to have_key(:error_details)
      end
    end

    context 'with a clock returning sub-microsecond times' do
      let(:now) { Time.zone.now.change(nsec: 123_456_789) }

      it 'reports stored true for this check' do
        allow(client).to receive(:confirm).and_return(confirmed)

        result = checker.call

        expect(result.stored).to eq(true)
        expect(VeteranStatusResult.find_by(user_id: user.id).checked_at.usec).to eq(123_456)
      end
    end
  end

  it 'does not hold a transaction or the user lock while calling VA' do
    baseline = ActiveRecord::Base.connection.open_transactions
    allow(User).to receive(:lock).and_call_original
    allow(client).to receive(:confirm) do
      expect(ActiveRecord::Base.connection.open_transactions).to eq(baseline)
      expect(User).not_to have_received(:lock)
      confirmed
    end

    expect(checker.call.stored).to eq(true)
    expect(User).to have_received(:lock)
  end

  it 'reports consent_required and logs no status when consent is revoked during the VA call' do
    allow(client).to receive(:confirm) do
      VeteranStatus::RevokeRetrieval.new(user:).call
      confirmed
    end

    result = checker.call

    expect(result.stored).to eq(false)
    expect(result.error).to eq(:consent_required)
    expect(result.success?).to eq(false)
    expect(VeteranStatusResult.where(user_id: user.id)).to be_empty
    expect(analytics).to have_logged_event(
      :veteran_status_checked,
      success: false,
      stored: false,
      error_details: { base: { consent_required: true } },
      outcome: 'va_result',
      source:,
    )
    expect_no_status_logged
  end

  describe 'PII' do
    let(:pii_values) do
      [
        applicant[:first_name],
        applicant[:last_name],
        applicant[:address1],
        applicant[:dob],
        '59010',
        applicant[:city],
      ]
    end

    def call_capturing_rails_log
      log = StringIO.new
      logger = ActiveSupport::Logger.new(log)
      logger.level = :debug
      original_rails_logger = Rails.logger
      original_ar_logger = ActiveRecord::Base.logger
      Rails.logger = logger
      ActiveRecord::Base.logger = logger
      result = begin
        checker.call
      rescue StandardError => e
        # Re-raised by design; its message is checked separately, not as an output.
        @raised = e
        nil
      end
      [result, log.string]
    ensure
      Rails.logger = original_rails_logger
      ActiveRecord::Base.logger = original_ar_logger
    end

    shared_examples 'no PII exposed' do
      it 'never logs or exposes PII or the status' do
        result, rails_log = call_capturing_rails_log

        outputs = { analytics: analytics.events.to_json, rails_log: }
        if result
          outputs[:inspect] = result.inspect
          outputs[:to_h] = result.to_h.to_json
        end
        expect(checked_events.size).to eq(1)
        pii_values.each do |value|
          outputs.each do |name, output|
            expect(output).not_to include(value), "#{name} includes #{value}"
          end
        end
        expect(outputs[:analytics]).not_to match(status_pattern)
        expect(rails_log).not_to match(status_pattern)
      end
    end

    context 'on the confirmed path' do
      before { allow(client).to receive(:confirm).and_return(confirmed) }

      it_behaves_like 'no PII exposed'
    end

    context 'on the not-confirmed path' do
      before { allow(client).to receive(:confirm).and_return(not_confirmed_with('NOT_TITLE_38')) }

      it_behaves_like 'no PII exposed'
    end

    context 'on the missing-fields path' do
      let(:pii) { Pii::Attributes.new_from_hash(applicant.merge(zipcode: nil)) }

      it_behaves_like 'no PII exposed'
    end

    context 'when recording raises with PII and the status in its message' do
      before do
        allow(client).to receive(:confirm).and_return(not_confirmed_with('NOT_TITLE_38'))
        allow(VeteranStatusResult).to receive(:record!).and_raise(
          ActiveRecord::StatementInvalid, "NOT_TITLE_38 #{pii_values.join(' ')}"
        )
      end

      it_behaves_like 'no PII exposed'

      it 're-raises the original exception' do
        call_capturing_rails_log
        expect(@raised).to be_a(ActiveRecord::StatementInvalid)
      end
    end

    context 'on the unexpected-exception path' do
      before do
        allow(client).to receive(:confirm).and_raise(
          RuntimeError, "boom #{pii_values.join(' ')}"
        )
      end

      it_behaves_like 'no PII exposed'
    end

    context 'through the real mock client' do
      let(:client) { nil }
      let(:pii) do
        Pii::Attributes.new_from_hash(
          applicant.merge(last_name: VeteranStatus::Mock::ConfirmationMockClient::CONFIRMED_LAST_NAME),
        )
      end
      let(:pii_values) do
        [
          VeteranStatus::Mock::ConfirmationMockClient::CONFIRMED_LAST_NAME,
          applicant[:first_name],
          applicant[:address1],
          applicant[:dob],
          '59010',
          applicant[:city],
        ]
      end

      it_behaves_like 'no PII exposed'
    end
  end

  it 'logs the event exactly once per call' do
    allow(client).to receive(:confirm).and_return(confirmed, timeout)

    checker.call
    expect(checked_events.size).to eq(1)

    checker.call
    expect(checked_events.size).to eq(2)
  end

  context 'end to end through the real client factory' do
    let(:client) { nil }
    let(:mock) { VeteranStatus::Mock::ConfirmationMockClient }

    it 'uses the mock client in test' do
      expect(IdentityConfig.store.va_lighthouse_confirmation_mock_enabled).to eq(true)
    end

    it 'confirms and stores for the confirmed trigger' do
      expect(VeteranStatus::ConfirmationClientFactory).to receive(:build).and_call_original
      pii.last_name = mock::CONFIRMED_LAST_NAME

      result = checker.call

      expect(result.confirmation_result.status).to eq(:confirmed)
      expect(result.stored).to eq(true)
      expect(result.success?).to eq(true)
      expect(VeteranStatusResult.find_by(user_id: user.id).confirmed?).to eq(true)
    end

    it 'returns an error and stores nothing for the timeout trigger' do
      pii.last_name = mock::TIMEOUT_LAST_NAME

      result = checker.call

      expect(result.confirmation_result.status).to eq(:error)
      expect(result.confirmation_result.reason).to eq('timeout')
      expect(result.stored).to eq(false)
      expect(VeteranStatusResult.where(user_id: user.id)).to be_empty
    end
  end
end
