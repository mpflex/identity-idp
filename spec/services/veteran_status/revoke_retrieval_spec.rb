require 'rails_helper'

RSpec.describe VeteranStatus::RevokeRetrieval do
  subject(:revoke) { described_class.new(user:) }

  let(:user) { create(:user) }
  let(:other_user) { create(:user) }

  describe '#call' do
    let!(:result) { create(:veteran_status_result, user:) }
    let!(:history) { create(:veteran_service_history_result, user:) }
    let!(:other_history) { create(:veteran_service_history_result, user: other_user) }
    let!(:rating) { create(:veteran_disability_rating_result, user:) }
    let!(:other_rating) { create(:veteran_disability_rating_result, user: other_user) }
    let!(:retrieve) { create(:user_consent_veteran_status, user:) }
    let!(:share_a) { create(:user_consent_veteran_status, :share, user:) }
    let!(:share_b) { create(:user_consent_veteran_status, :share, user:) }
    let!(:other_share) { create(:user_consent_veteran_status, :share, user: other_user) }
    let!(:other_result) { create(:veteran_status_result, user: other_user) }

    it 'revokes all active consents and destroys the result' do
      expect(revoke.call).to eq(true)

      expect([retrieve, share_a, share_b].map { |c| c.reload.is_revoked }).to all(eq(true))
      expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
      expect(VeteranStatusResult.where(user_id: user.id)).to be_empty
      expect(VeteranServiceHistoryResult.where(user_id: user.id)).to be_empty
      expect(VeteranDisabilityRatingResult.where(user_id: user.id)).to be_empty
    end

    it 'takes a row lock on the user' do
      expect(User).to receive(:lock).with('FOR NO KEY UPDATE').and_call_original

      revoke.call
    end

    it 'keeps the revoked consent rows' do
      expect { revoke.call }.not_to change { UserConsentVeteranStatus.count }
    end

    it "leaves another user's records alone" do
      revoke.call

      expect(other_share.reload.is_revoked).to eq(false)
      expect(other_result.reload).to be_present
      expect(other_history.reload).to be_present
      expect(other_rating.reload).to be_present
    end

    it 'clears the cached association on the user without a reload' do
      expect(user.veteran_status_result).to eq(result)
      expect(user.veteran_service_history_result).to eq(history)
      expect(user.veteran_disability_rating_result).to eq(rating)
      expect(user.veteran_status_consents.to_a).to be_present

      revoke.call

      expect(user.veteran_status_result).to be_nil
      expect(user.veteran_service_history_result).to be_nil
      expect(user.veteran_disability_rating_result).to be_nil
      expect(user.veteran_status_consents.map(&:is_revoked)).to all(eq(true))
    end

    it 'is idempotent' do
      revoke.call

      expect(described_class.new(user:).call).to eq(true)
      expect(UserConsentVeteranStatus.where(user:).count).to eq(3)
      expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
      expect(VeteranStatusResult.where(user_id: user.id)).to be_empty
      expect(VeteranServiceHistoryResult.where(user_id: user.id)).to be_empty
    end

    it 'rolls back both deletions and consent changes when history deletion fails' do
      allow(VeteranServiceHistoryResult).to receive(:find_by)
        .with(user_id: user.id).and_return(history)
      allow(history).to receive(:destroy!).and_raise(ActiveRecord::RecordNotDestroyed)

      expect { revoke.call }.to raise_error(ActiveRecord::RecordNotDestroyed)

      expect([retrieve, share_a, share_b].map { |c| c.reload.is_revoked }).to all(eq(false))
      expect(VeteranStatusResult.exists?(result.id)).to eq(true)
      expect(VeteranServiceHistoryResult.exists?(history.id)).to eq(true)
    end

    it 'rolls back every deletion and consent change when rating deletion fails' do
      allow(VeteranDisabilityRatingResult).to receive(:find_by)
        .with(user_id: user.id).and_return(rating)
      allow(rating).to receive(:destroy!).and_raise(ActiveRecord::RecordNotDestroyed)

      expect { revoke.call }.to raise_error(ActiveRecord::RecordNotDestroyed)

      expect([retrieve, share_a, share_b].map { |c| c.reload.is_revoked }).to all(eq(false))
      expect(VeteranStatusResult.exists?(result.id)).to eq(true)
      expect(VeteranServiceHistoryResult.exists?(history.id)).to eq(true)
      expect(VeteranDisabilityRatingResult.exists?(rating.id)).to eq(true)
    end

    it 'is atomic when destroying the result fails' do
      allow(VeteranStatusResult).to receive(:find_by).with(user_id: user.id).and_return(result)
      allow(result).to receive(:destroy!).and_raise(ActiveRecord::RecordNotDestroyed)

      expect { revoke.call }.to raise_error(ActiveRecord::RecordNotDestroyed)

      expect([retrieve, share_a, share_b].map { |c| c.reload.is_revoked }).to all(eq(false))
      expect(VeteranStatusResult.exists?(result.id)).to eq(true)
    end
  end

  context 'when there is nothing to revoke' do
    it 'returns true and changes nothing' do
      expect { expect(revoke.call).to eq(true) }
        .not_to change { [UserConsentVeteranStatus.count, VeteranStatusResult.count] }
    end
  end
end
