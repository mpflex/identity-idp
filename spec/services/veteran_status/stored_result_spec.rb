require 'rails_helper'

RSpec.describe VeteranStatus::StoredResult do
  subject(:read) { described_class.new(user:).call }

  let(:user) { create(:user) }
  let!(:profile) { create(:profile, :active, user:, verified_at: 1.day.ago) }
  let!(:consent) { create(:user_consent_veteran_status, user:) }
  let!(:record) { create(:veteran_status_result, user:) }

  it 'returns a redacted snapshot, decrypting exactly once without writes' do
    allow(VeteranStatusResult).to receive(:find_by).with(user_id: user.id).and_return(record)
    expect(record).to receive(:result).once.and_call_original
    expect(record).not_to receive(:save!)
    expect(record).not_to receive(:destroy!)

    result = read

    expect(result.status).to eq(:confirmed)
    expect(result.reason).to be_nil
    expect(result.checked_at).to eq(record.checked_at)
    expect(result.inspect).not_to include('confirmed', record.checked_at.to_s)
  end

  VeteranStatusResult::STORABLE_REASONS.each do |reason|
    it "returns the normalized not-confirmed reason #{reason}" do
      record.update!(result: { status: :not_confirmed, reason: })
      expect(read.reason).to eq(reason)
      expect(read.status).to eq(:not_confirmed)
    end
  end

  [nil, 'future_reason'].each do |reason|
    it 'normalizes an unknown not-confirmed reason' do
      record.result = { status: :not_confirmed, reason: }
      record.save!(validate: false)
      expect(read.reason).to eq('UNRECOGNIZED')
    end
  end

  [[:error, nil], [:confirmed, 'ERROR'], [nil, nil]].each do |status, reason|
    it 'rejects an invalid combination' do
      record.result = { status:, reason: }
      record.save!(validate: false)
      expect(read).to be_nil
    end
  end

  it 'does not trust a cached association after revocation' do
    user.veteran_status_consents.load
    user.veteran_status_result
    consent.revoke!
    expect(read).to be_nil
  end

  it 'does not trust a cached result association after deletion' do
    user.veteran_status_result
    record.destroy!
    expect(read).to be_nil
  end

  it 'requires an active profile before querying consent' do
    profile.update!(active: false)
    user.reload
    expect(UserConsentVeteranStatus).not_to receive(:retrieve_granted?)
    expect(read).to be_nil
  end

  it 'requires retrieve consent, not share-only consent' do
    consent.destroy!
    create(:user_consent_veteran_status, :share, user:)
    expect(read).to be_nil
  end

  it 'requires consent' do
    consent.destroy!
    expect(read).to be_nil
  end

  it 'rejects consent at the exact expiration boundary' do
    freeze_time do
      consent.update!(created_at: UserConsentVeteranStatus.consent_expiration.ago)
      expect(read).to be_nil
    end
  end

  it 'rejects expired consent' do
    consent.update!(created_at: (UserConsentVeteranStatus.consent_expiration + 1.day).ago)
    expect(read).to be_nil
  end

  it 'rejects results at the exact expiration boundary without decrypting' do
    freeze_time do
      profile.update!(verified_at: (VeteranStatusResult.validity_period + 1.day).ago)
      record.update!(checked_at: VeteranStatusResult.validity_period.ago)
      expect_any_instance_of(VeteranStatusResult).not_to receive(:result)
      expect(read).to be_nil
    end
  end

  it 'accepts a result one second inside the validity window' do
    freeze_time do
      profile.update!(verified_at: (VeteranStatusResult.validity_period + 1.day).ago)
      record.update!(checked_at: VeteranStatusResult.validity_period.ago + 1.second)
      expect(read.status).to eq(:confirmed)
    end
  end

  [0, -1].each do |offset|
    it 'rejects a result at or before verification without decrypting' do
      record.update!(checked_at: profile.verified_at + offset.seconds)
      expect_any_instance_of(VeteranStatusResult).not_to receive(:result)
      expect(read).to be_nil
    end
  end

  it 'rejects a profile belonging to another user without decrypting' do
    allow(user).to receive(:active_profile).and_return(create(:profile, :active))
    expect_any_instance_of(VeteranStatusResult).not_to receive(:result)
    expect(read).to be_nil
  end

  it 'fails closed on corrupt ciphertext without logging or mutating' do
    record.update_column(:encrypted_result, 'synthetic corrupt ciphertext')
    expect(Rails.logger).not_to receive(:warn)
    expect(Rails.logger).not_to receive(:error)
    expect { expect(read).to be_nil }.not_to change { record.reload.attributes }
  end

  it 'fails closed on ciphertext belonging to another user' do
    other = create(:veteran_status_result)
    record.update_column(:encrypted_result, other.encrypted_result)
    expect(read).to be_nil
  end

  it 'does not swallow unrelated errors' do
    allow(VeteranStatusResult).to receive(:find_by).and_raise(ActiveRecord::StatementInvalid)
    expect { read }.to raise_error(ActiveRecord::StatementInvalid)
  end
end
