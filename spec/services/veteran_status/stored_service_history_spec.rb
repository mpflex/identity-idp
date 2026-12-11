require 'rails_helper'

RSpec.describe VeteranStatus::StoredServiceHistory do
  subject(:read) { described_class.new(user:).call }

  let(:user) { create(:user) }
  let!(:profile) { create(:profile, :active, user:, verified_at: 1.day.ago) }
  let!(:consent) { create(:user_consent_veteran_status, user:) }
  let!(:record) { create(:veteran_service_history_result, user:) }

  it 'returns a redacted, current snapshot without writing or caching associations' do
    allow(VeteranServiceHistoryResult).to receive(:find_by)
      .with(user_id: user.id).and_return(record)
    expect(record).to receive(:result).once.and_call_original
    expect(record).not_to receive(:save!)

    snapshot = read

    expect(snapshot.status).to eq(:found)
    expect(snapshot.episodes.first.branch_of_service).to eq('Army')
    expect(snapshot.military_summary.regular_active_duty_days).to be_positive
    expect(snapshot.checked_at).to eq(record.checked_at)
    expect(snapshot.inspect).not_to include('Army', 'found', record.checked_at.to_s)
  end

  it 'returns not_found without inferring veteran status' do
    record.update!(
      result: VeteranStatus::ServiceHistoryResult.not_found(checked_at: record.checked_at),
    )

    expect(read.status).to eq(:not_found)
    expect(read.episodes).to be_empty
    expect(read.military_summary).to be_nil
    expect(read).not_to respond_to(:is_veteran)
  end

  it 'does not trust cached consent or result associations' do
    user.veteran_status_consents.load
    user.veteran_service_history_result
    consent.revoke!

    expect(read).to be_nil
  end

  it 'does not trust a cached result after deletion' do
    user.veteran_service_history_result
    record.destroy!

    expect(read).to be_nil
  end

  it 'requires an active profile before checking consent' do
    profile.update!(active: false)
    user.reload
    expect(UserConsentVeteranStatus).not_to receive(:retrieve_granted?)

    expect(read).to be_nil
  end

  it 'requires retrieve consent rather than share consent' do
    consent.destroy!
    create(:user_consent_veteran_status, :share, user:)

    expect(read).to be_nil
  end

  it 'rejects expired consent at its boundary' do
    freeze_time do
      consent.update!(created_at: UserConsentVeteranStatus.consent_expiration.ago)

      expect(read).to be_nil
    end
  end

  it 'rejects results at the validity boundary before decrypting' do
    freeze_time do
      profile.update!(verified_at: (VeteranStatusResult.validity_period + 1.day).ago)
      record.update!(checked_at: VeteranStatusResult.validity_period.ago)
      expect_any_instance_of(VeteranServiceHistoryResult).not_to receive(:result)

      expect(read).to be_nil
    end
  end

  it 'accepts a result one second inside the validity window' do
    freeze_time do
      profile.update!(verified_at: (VeteranStatusResult.validity_period + 1.day).ago)
      record.update!(checked_at: VeteranStatusResult.validity_period.ago + 1.second)

      expect(read.status).to eq(:found)
    end
  end

  [0, -1].each do |seconds|
    it 'rejects results at or before profile verification before decrypting' do
      record.update!(checked_at: profile.verified_at + seconds)
      expect_any_instance_of(VeteranServiceHistoryResult).not_to receive(:result)

      expect(read).to be_nil
    end
  end

  it 'rejects a missing verification timestamp or another user\'s profile' do
    profile.update!(verified_at: nil)
    expect(read).to be_nil
    allow(user).to receive(:active_profile).and_return(create(:profile, :active))
    expect(read).to be_nil
  end

  it 'returns nothing when no result exists' do
    record.destroy!

    expect(read).to be_nil
  end

  it 'fails closed on corrupt ciphertext without writes or log output' do
    record.update_column(:encrypted_result, 'synthetic corrupt ciphertext')
    expect(Rails.logger).not_to receive(:warn)
    expect(Rails.logger).not_to receive(:error)

    expect { expect(read).to be_nil }.not_to change { record.reload.attributes }
  end

  it 'fails closed on another user\'s ciphertext' do
    other = create(:veteran_service_history_result)
    record.update_column(:encrypted_result, other.encrypted_result)

    expect(read).to be_nil
  end

  it 'does not swallow unrelated database errors' do
    allow(VeteranServiceHistoryResult).to receive(:find_by).and_raise(ActiveRecord::StatementInvalid)

    expect { read }.to raise_error(ActiveRecord::StatementInvalid)
  end
end
