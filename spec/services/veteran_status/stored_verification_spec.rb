require 'rails_helper'

RSpec.describe VeteranStatus::StoredVerification do
  let(:user) { create(:user) }
  let!(:profile) { create(:profile, :active, user:, verified_at: 1.day.ago) }
  let!(:consent) { create(:user_consent_veteran_status, user:) }
  let(:checked_at) { Time.zone.now.change(usec: 0) }
  let!(:status) do
    create(
      :veteran_status_result, user:, checked_at:,
                              source: VeteranStatus::LighthouseVerificationClient::STATUS_SOURCE
    )
  end
  let!(:history) { create(:veteran_service_history_result, user:, checked_at:) }

  subject(:read) { described_class.new(user:).call }

  it 'reads a coherent pair without requiring decrypted profile PII' do
    result = read
    expect(result.confirmation_result).to be_confirmed
    expect(result.service_history_result.episodes.first.branch_of_service).to eq('Army')
    expect(result.checked_at).to eq(checked_at)
    expect(result.inspect).not_to include('Army', 'confirmed', checked_at.to_s)
  end

  context 'when disability rating is disabled (the default)' do
    it 'does not query or decrypt even a matching corrupt rating, and still reads the pair' do
      rating = create(:veteran_disability_rating_result, user:, checked_at:)
      rating.update_column(:encrypted_result, 'synthetic corrupt ciphertext')
      attributes = rating.attributes
      expect(VeteranDisabilityRatingResult).not_to receive(:find_by)
      expect_any_instance_of(VeteranDisabilityRatingResult).not_to receive(:result)

      snapshot = read

      expect(snapshot.confirmation_result).to be_confirmed
      expect(snapshot.service_history_result).to be_found
      expect(snapshot.disability_rating_result).to be_nil
      expect(rating.reload.attributes).to eq(attributes)
    end
  end

  describe 'the disability rating when enabled' do
    before do
      allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
        .and_return(true)
    end

    it 'is included when it is from the same attempt, without exposing it' do
      create(:veteran_disability_rating_result, user:, checked_at:)

      expect(read.disability_rating_result.combined_rating).to eq(70)
      expect(read.inspect).not_to include('70')
    end

    it 'keeps a legacy pair saved without a rating readable' do
      expect(read.service_history_result).to be_found
      expect(read.disability_rating_result).to be_nil
    end

    it 'is left out when it is from another attempt' do
      create(:veteran_disability_rating_result, user:, checked_at: checked_at - 1.second)

      expect(read.service_history_result).to be_found
      expect(read.disability_rating_result).to be_nil
    end

    it 'is never decrypted when the pair is not current' do
      create(:veteran_disability_rating_result, user:, checked_at:)
      profile.update!(verified_at: checked_at)
      expect_any_instance_of(VeteranDisabilityRatingResult).not_to receive(:result)

      expect(read).to be_nil
    end

    it 'fails closed on corrupt rating ciphertext' do
      rating = create(:veteran_disability_rating_result, user:, checked_at:)
      rating.update_column(:encrypted_result, 'synthetic corrupt ciphertext')

      expect(read).to be_nil
    end
  end

  it 'does not combine a legacy API-key status with OAuth history' do
    status.update!(source: VeteranStatus::ConfirmationResult::SOURCE)
    expect(read).to be_nil
  end

  it 'does not combine different attempts or return only half a pair' do
    history.update!(checked_at: checked_at - 1.second)
    expect(read).to be_nil
    history.destroy!
    expect(read).to be_nil
  end

  it 'requires a verified profile, valid consent and a current pair' do
    consent.revoke!
    expect(read).to be_nil
    consent.update!(is_revoked: false, created_at: UserConsentVeteranStatus.consent_expiration.ago)
    expect(read).to be_nil
    consent.update!(created_at: Time.zone.now)
    profile.update!(verified_at: checked_at)
    expect(read).to be_nil
    profile.update!(active: false)
    user.reload
    expect(read).to be_nil
  end

  it 'rejects expired results before decrypting' do
    profile.update!(verified_at: 2.years.ago)
    status.update!(checked_at: VeteranStatusResult.validity_period.ago)
    history.update!(checked_at: status.checked_at)
    expect_any_instance_of(VeteranStatusResult).not_to receive(:result)
    expect(read).to be_nil
  end

  it 'fails closed on either corrupt ciphertext without logging or writing' do
    expect(Rails.logger).not_to receive(:warn)
    expect(Rails.logger).not_to receive(:error)
    history.update_column(:encrypted_result, 'synthetic corrupt ciphertext')
    expect { expect(read).to be_nil }.not_to change { status.reload.attributes }
  end

  it 'normalizes an unrecognized status reason without inferring not-a-veteran' do
    status.result = { status: :not_confirmed, reason: 'UNRECOGNIZED' }
    status.save!
    expect(read.confirmation_result.reason).to eq('UNRECOGNIZED')
    expect(read.confirmation_result.fields).to eq(is_veteran: nil)
  end

  it 'does not swallow database errors' do
    allow(VeteranStatusResult).to receive(:find_by).and_raise(ActiveRecord::StatementInvalid)
    expect { read }.to raise_error(ActiveRecord::StatementInvalid)
  end
end
