require 'rails_helper'

RSpec.describe VeteranStatus::VerificationSnapshotStore do
  let(:user) { create(:user) }
  let(:checked_at) { Time.zone.now.change(usec: 0) }
  let(:client) { VeteranStatus::Mock::VerificationMockClient.new(clock: -> { checked_at }) }
  let(:token) { VeteranStatus::Mock::VaScenarios.token_for('found') }
  let(:confirmation_result) { client.status(access_token: token) }
  let(:service_history_result) { client.service_history(access_token: token) }
  let(:disability_rating_result) { client.disability_rating(access_token: token) }

  subject(:store) do
    described_class.record!(
      user:, confirmation_result:, service_history_result:, disability_rating_result:,
    )
  end

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
      .and_return(true)
    UserConsentVeteranStatus.grant_retrieve!(user:)
  end

  context 'when disability rating is disabled' do
    before do
      allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
        .and_return(false)
    end

    it 'stores a status/history pair without a rating result, query or writer' do
      expect(VeteranDisabilityRatingResult).not_to receive(:find_by)
      expect(VeteranDisabilityRatingResult).not_to receive(:record!)

      outcome = described_class.record!(user:, confirmation_result:, service_history_result:)

      expect(outcome).to be_success
      expect(user.reload.veteran_status_result.checked_at)
        .to eq(user.veteran_service_history_result.checked_at)
      expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
    end

    it 'ignores supplied rating data and leaves an existing newer rating untouched' do
      rating = create(:veteran_disability_rating_result, user:, checked_at: checked_at + 1.day)
      attributes = rating.attributes

      expect(store).to be_success
      expect(rating.reload.attributes).to eq(attributes)
    end

    it 'preserves all prior rows when a requested history write fails' do
      previous = {
        status: create(:veteran_status_result, user:, checked_at: checked_at - 1.day),
        history: create(:veteran_service_history_result, user:, checked_at: checked_at - 1.day),
        rating: create(:veteran_disability_rating_result, user:, checked_at: checked_at - 1.day),
      }
      attributes = previous.transform_values(&:attributes)
      allow(VeteranServiceHistoryResult).to receive(:record!).and_return(nil)

      expect(store).not_to be_success
      expect(previous.transform_values { |record| record.reload.attributes }).to eq(attributes)
    end
  end

  it 'requires a rating result when rating is enabled' do
    outcome = described_class.record!(user:, confirmation_result:, service_history_result:)

    expect(outcome.error_reason).to eq('not_storable')
    expect(VeteranStatusResult.where(user:)).to be_empty
    expect(VeteranServiceHistoryResult.where(user:)).to be_empty
  end

  it 'saves every normalized result from the same attempt' do
    expect(store).to be_success
    expect(user.reload.veteran_status_result.status).to eq(:confirmed)
    expect(user.veteran_service_history_result.result).to be_found
    expect(user.veteran_disability_rating_result.result.combined_rating).to eq(70)
    expect(
      [user.veteran_service_history_result, user.veteran_disability_rating_result]
        .map(&:checked_at).uniq,
    ).to eq([user.veteran_status_result.checked_at])
  end

  it 'requires consent after taking the shared user lock' do
    allow(VeteranStatus::UserLock).to receive(:acquire!).and_wrap_original do |original, owner|
      original.call(owner)
      UserConsentVeteranStatus.active.retrieve.where(user:).update_all(is_revoked: true)
    end

    expect(store.error_reason).to eq('consent_required')
    expect(VeteranStatusResult.where(user:)).to be_empty
    expect(VeteranServiceHistoryResult.where(user:)).to be_empty
    expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
  end

  %i[status history rating].each do |kind|
    it "keeps every previous row if #{kind} already has an equal or newer result" do
      previous = {
        status: create(:veteran_status_result, user:, checked_at: checked_at - 1.day),
        history: create(:veteran_service_history_result, user:, checked_at: checked_at - 1.day),
        rating: create(:veteran_disability_rating_result, user:, checked_at: checked_at - 1.day),
      }
      previous[kind].update!(checked_at:)
      old_attributes = previous.transform_values(&:attributes)

      expect(store.error_reason).to eq('newer_result_kept')
      expect(previous.transform_values { |record| record.reload.attributes }).to eq(old_attributes)
    end
  end

  it 'rolls back the status write when history persistence fails and clears cached associations' do
    previous_status = create(:veteran_status_result, :not_confirmed, user:, checked_at: 1.day.ago)
    old_status = previous_status.attributes
    user.veteran_status_result
    allow(VeteranServiceHistoryResult).to receive(:record!).and_raise(ActiveRecord::StatementInvalid)

    expect { store }.to raise_error(ActiveRecord::StatementInvalid)

    expect(previous_status.reload.attributes).to eq(old_status)
    expect(user.veteran_status_result.result).to eq(previous_status.result)
    expect(VeteranServiceHistoryResult.where(user:)).to be_empty
  end

  it 'does not commit a status-only result if history unexpectedly declines the write' do
    allow(VeteranServiceHistoryResult).to receive(:record!).and_return(nil)

    expect(store).not_to be_success
    expect(VeteranStatusResult.where(user:)).to be_empty
    expect(VeteranServiceHistoryResult.where(user:)).to be_empty
  end

  it 'rolls back status and history when the rating write fails or declines' do
    allow(VeteranDisabilityRatingResult).to receive(:record!).and_return(nil)

    expect(store).not_to be_success
    expect(VeteranStatusResult.where(user:)).to be_empty
    expect(VeteranServiceHistoryResult.where(user:)).to be_empty

    allow(VeteranDisabilityRatingResult).to receive(:record!)
      .and_raise(ActiveRecord::StatementInvalid)
    expect do
      described_class.record!(
        user:, confirmation_result:, service_history_result:, disability_rating_result:,
      )
    end.to raise_error(ActiveRecord::StatementInvalid)
    expect(VeteranStatusResult.where(user:)).to be_empty
    expect(VeteranServiceHistoryResult.where(user:)).to be_empty
  end

  %i[declines raises].each do |failure|
    it "preserves prior rows and clears cached replacements when the rating writer #{failure}" do
      previous = {
        veteran_status_result: create(
          :veteran_status_result, user:, checked_at: checked_at - 1.day
        ),
        veteran_service_history_result: create(
          :veteran_service_history_result, user:, checked_at: checked_at - 1.day
        ),
        veteran_disability_rating_result: create(
          :veteran_disability_rating_result, user:, checked_at: checked_at - 1.day
        ),
      }
      old_attributes = previous.transform_values(&:attributes)
      previous.each_key { |association| user.public_send(association) }
      writer = allow(VeteranDisabilityRatingResult).to receive(:record!)

      if failure == :raises
        writer.and_raise(ActiveRecord::StatementInvalid)
        expect { store }.to raise_error(ActiveRecord::StatementInvalid)
      else
        writer.and_return(nil)
        expect(store.error_reason).to eq('not_stored')
      end

      expect(previous.transform_values { |record| record.reload.attributes }).to eq(old_attributes)
      previous.each_key do |association|
        expect(user.association(association)).not_to be_loaded
        expect(user.public_send(association).attributes).to eq(old_attributes[association])
      end
    end
  end

  {
    no_rating: -> { { 'data' => { 'attributes' => { 'combined_disability_rating' => nil } } } },
    not_found: nil,
  }.each do |kind, body|
    it "saves a #{kind} disability rating snapshot" do
      rating = if body
                 VeteranStatus::DisabilityRatingResult.from_response_body(body.call, checked_at:)
               else
                 VeteranStatus::DisabilityRatingResult.not_found(checked_at:)
               end

      outcome = described_class.record!(
        user:, confirmation_result:, service_history_result:, disability_rating_result: rating,
      )

      expect(outcome).to be_success
      stored = user.reload.veteran_disability_rating_result.result
      expect(stored.status).to eq(rating.status)
      expect(stored.combined_rating).to be_nil
    end
  end

  context 'when either response is an error' do
    it 'does not store a pair with an errored status' do
      outcome = described_class.record!(
        user:,
        confirmation_result: VeteranStatus::ConfirmationResult.error(
          reason: 'timeout',
          checked_at:,
        ),
        service_history_result:,
        disability_rating_result:,
      )
      expect(outcome).not_to be_success
      expect(VeteranStatusResult.where(user:)).to be_empty
      expect(VeteranServiceHistoryResult.where(user:)).to be_empty
    end

    it 'does not store a pair with errored history' do
      outcome = described_class.record!(
        user:,
        confirmation_result:,
        service_history_result: VeteranStatus::ServiceHistoryResult.error(
          reason: 'timeout', checked_at:,
        ),
        disability_rating_result:,
      )
      expect(outcome).not_to be_success
      expect(VeteranStatusResult.where(user:)).to be_empty
    end

    it 'does not store a snapshot with an errored disability rating' do
      outcome = described_class.record!(
        user:,
        confirmation_result:,
        service_history_result:,
        disability_rating_result: VeteranStatus::DisabilityRatingResult.error(
          reason: 'timeout', checked_at:,
        ),
      )
      expect(outcome.error_reason).to eq('not_storable')
      expect(VeteranStatusResult.where(user:)).to be_empty
      expect(VeteranServiceHistoryResult.where(user:)).to be_empty
    end
  end

  it 'requires matching timestamps so results cannot look like one mixed refresh' do
    outcome = described_class.record!(
      user:, confirmation_result: confirmation_result.with(checked_at: checked_at - 1.second),
      service_history_result:, disability_rating_result:
    )
    expect(outcome.error_reason).to eq('snapshot_mismatch')
    expect(VeteranStatusResult.where(user:)).to be_empty
  end

  it 'requires the disability rating to come from the same attempt' do
    older_rating = VeteranStatus::Mock::VerificationMockClient
      .new(clock: -> { checked_at - 1.second })
      .disability_rating(access_token: token)

    outcome = described_class.record!(
      user:, confirmation_result:, service_history_result:,
      disability_rating_result: older_rating
    )
    expect(outcome.error_reason).to eq('snapshot_mismatch')
    expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
  end
end
