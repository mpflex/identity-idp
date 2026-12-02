require 'rails_helper'

RSpec.describe UserConsentVeteranStatus do
  let(:user) { create(:user) }
  let(:target_app) { 'urn:gov:gsa:openidconnect:sp:fake-target' }

  describe 'associations' do
    it { is_expected.to belong_to(:user).inverse_of(:veteran_status_consents) }

    it 'uses the user_consent_veteran_status table' do
      expect(described_class.table_name).to eq('user_consent_veteran_status')
    end
  end

  describe 'validations' do
    it 'requires a user' do
      consent = described_class.new(user: nil, consent_type: described_class::RETRIEVE)

      expect(consent).not_to be_valid
      expect(consent.errors[:user]).to be_present
    end

    it 'is invalid for retrieve with a target_app' do
      consent = described_class.new(user:, consent_type: described_class::RETRIEVE, target_app:)

      expect(consent).not_to be_valid
      expect(consent.errors[:target_app]).to be_present
    end

    it 'is invalid for share without a target_app' do
      consent = described_class.new(user:, consent_type: described_class::SHARE, target_app: nil)

      expect(consent).not_to be_valid
      expect(consent.errors[:target_app]).to be_present
    end

    it 'is invalid for an unknown consent_type' do
      consent = described_class.new(user:, consent_type: 'bogus')

      expect(consent).not_to be_valid
      expect(consent.errors[:consent_type]).to be_present
    end

    it 'is valid for retrieve without a target_app' do
      expect(described_class.new(user:, consent_type: described_class::RETRIEVE)).to be_valid
    end

    it 'is valid for share with a target_app' do
      expect(described_class.new(user:, consent_type: described_class::SHARE, target_app:))
        .to be_valid
    end
  end

  describe 'database check constraint' do
    it 'rejects retrieve with a target_app' do
      consent = described_class.new(user:, consent_type: described_class::RETRIEVE, target_app:)

      expect { consent.save!(validate: false) }.to raise_error(ActiveRecord::CheckViolation)
    end

    it 'rejects share without a target_app' do
      consent = described_class.new(user:, consent_type: described_class::SHARE, target_app: nil)

      expect { consent.save!(validate: false) }.to raise_error(ActiveRecord::CheckViolation)
    end

    it 'rejects an unknown consent_type' do
      consent = described_class.new(user:, consent_type: 'bogus', target_app: nil)

      expect { consent.save!(validate: false) }.to raise_error(ActiveRecord::CheckViolation)
    end
  end

  describe 'active retrieve uniqueness' do
    it 'rejects a second active retrieve consent for the same user' do
      create(:user_consent_veteran_status, user:)
      duplicate = build(:user_consent_veteran_status, user:)

      expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'allows an active retrieve consent for another user' do
      create(:user_consent_veteran_status, user:)

      expect { create(:user_consent_veteran_status) }.not_to raise_error
    end

    it 'allows a new active retrieve consent after the prior one is revoked' do
      create(:user_consent_veteran_status, user:).revoke!

      expect { create(:user_consent_veteran_status, user:) }.not_to raise_error
    end
  end

  describe 'active share uniqueness' do
    it 'rejects a second active share consent for the same target_app' do
      create(:user_consent_veteran_status, :share, user:, target_app:)
      duplicate = build(:user_consent_veteran_status, :share, user:, target_app:)

      expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'allows an active share consent for a different target_app' do
      create(:user_consent_veteran_status, :share, user:, target_app:)

      expect do
        create(:user_consent_veteran_status, :share, user:, target_app: "#{target_app}-other")
      end.not_to raise_error
    end

    it 'allows a new active share consent after the prior one is revoked' do
      create(:user_consent_veteran_status, :share, user:, target_app:).revoke!

      expect { create(:user_consent_veteran_status, :share, user:, target_app:) }
        .not_to raise_error
    end

    it 'allows an active retrieve and an active share consent to coexist' do
      create(:user_consent_veteran_status, user:)

      expect { create(:user_consent_veteran_status, :share, user:, target_app:) }
        .not_to raise_error
    end
  end

  describe 'scopes' do
    before do
      allow(IdentityConfig.store).to receive(:veteran_status_consent_expiration_in_days)
        .and_return(365)
    end

    let!(:retrieve) { create(:user_consent_veteran_status, user:) }
    let!(:share) { create(:user_consent_veteran_status, :share, user:, target_app:) }
    let!(:revoked) do
      create(
        :user_consent_veteran_status, :share,
        user:, target_app: 'fake-revoked', is_revoked: true
      )
    end
    let!(:expired) do
      create(:user_consent_veteran_status, :share, user:, target_app: 'fake-expired').tap do |c|
        c.update!(created_at: 366.days.ago)
      end
    end

    it '.active excludes revoked consents' do
      expect(described_class.active).to contain_exactly(retrieve, share, expired)
    end

    it '.unexpired excludes consents older than the expiration window' do
      expect(described_class.unexpired).to contain_exactly(retrieve, share, revoked)
    end

    it '.unexpired excludes a consent exactly at the boundary and includes one second newer' do
      freeze_time do
        at_boundary = create(
          :user_consent_veteran_status, :share,
          user:, target_app: 'fake-boundary',
          created_at: described_class.consent_expiration.ago
        )
        inside = create(
          :user_consent_veteran_status, :share,
          user:, target_app: 'fake-inside',
          created_at: described_class.consent_expiration.ago + 1.second
        )

        expect(described_class.unexpired).not_to include(at_boundary)
        expect(described_class.unexpired).to include(inside)
      end
    end

    it '.retrieve returns retrieve consents' do
      expect(described_class.retrieve).to contain_exactly(retrieve)
    end

    it '.share returns share consents' do
      expect(described_class.share).to contain_exactly(share, revoked, expired)
    end
  end

  describe '.consent_expiration' do
    it 'reads the expiration in days from config' do
      allow(IdentityConfig.store).to receive(:veteran_status_consent_expiration_in_days)
        .and_return(30)

      expect(described_class.consent_expiration).to eq(30.days)
    end
  end

  describe '#retrieve? and #share?' do
    it 'reflects the consent_type' do
      retrieve = build(:user_consent_veteran_status)
      share = build(:user_consent_veteran_status, :share)

      expect([retrieve.retrieve?, retrieve.share?]).to eq([true, false])
      expect([share.retrieve?, share.share?]).to eq([false, true])
    end
  end

  describe '#unexpired?' do
    before do
      allow(IdentityConfig.store).to receive(:veteran_status_consent_expiration_in_days)
        .and_return(365)
    end

    around do |example|
      freeze_time { example.run }
    end

    it 'is true just inside the expiration window' do
      consent = create(
        :user_consent_veteran_status,
        user:, created_at: described_class.consent_expiration.ago + 1.second,
      )

      expect(consent.unexpired?).to eq(true)
    end

    it 'is false exactly at the expiration boundary' do
      consent = create(
        :user_consent_veteran_status,
        user:, created_at: described_class.consent_expiration.ago,
      )

      expect(consent.unexpired?).to eq(false)
    end

    it 'is false past the expiration window' do
      consent = create(:user_consent_veteran_status, user:, created_at: 366.days.ago)

      expect(consent.unexpired?).to eq(false)
    end
  end

  describe '.retrieve_granted?' do
    it 'is true with an active, unexpired retrieve consent' do
      create(:user_consent_veteran_status, user:)

      expect(described_class.retrieve_granted?(user)).to eq(true)
    end

    it 'is false with a revoked retrieve consent' do
      create(:user_consent_veteran_status, user:, is_revoked: true)

      expect(described_class.retrieve_granted?(user)).to eq(false)
    end

    it 'is false with an expired retrieve consent' do
      create(
        :user_consent_veteran_status,
        user:,
        created_at: (described_class.consent_expiration + 1.day).ago,
      )

      expect(described_class.retrieve_granted?(user)).to eq(false)
    end

    it 'is false with only a share consent' do
      create(:user_consent_veteran_status, :share, user:, target_app:)

      expect(described_class.retrieve_granted?(user)).to eq(false)
    end

    it "is false with only another user's retrieve consent" do
      create(:user_consent_veteran_status, user: create(:user))

      expect(described_class.retrieve_granted?(user)).to eq(false)
    end
  end

  describe '.grant_retrieve!' do
    it 'takes a row lock on the user' do
      expect(User).to receive(:lock).with('FOR NO KEY UPDATE').and_call_original

      described_class.grant_retrieve!(user:)
    end

    it 'creates an active retrieve consent when none exists' do
      consent = nil
      expect { consent = described_class.grant_retrieve!(user:) }
        .to change { described_class.count }.by(1)

      expect(consent).to be_persisted
      expect(consent.retrieve?).to eq(true)
      expect(consent.is_revoked).to eq(false)
      expect(consent.target_app).to be_nil
      expect(consent.user).to eq(user)
    end

    it 'refreshes created_at on an existing active consent' do
      existing = create(:user_consent_veteran_status, user:, created_at: 400.days.ago)

      consent = nil
      freeze_time do
        expect { consent = described_class.grant_retrieve!(user:) }
          .not_to change { described_class.count }

        expect(consent.id).to eq(existing.id)
        expect(existing.reload.created_at).to eq(Time.zone.now)
      end
    end

    it 'creates a new consent when only a revoked one exists' do
      revoked = create(:user_consent_veteran_status, user:, is_revoked: true)

      consent = nil
      expect { consent = described_class.grant_retrieve!(user:) }
        .to change { described_class.count }.by(1)

      expect(consent.id).not_to eq(revoked.id)
      expect(consent.is_revoked).to eq(false)
      expect(revoked.reload.is_revoked).to eq(true)
    end

    it 'does not touch share consents' do
      share = create(:user_consent_veteran_status, :share, user:, created_at: 10.days.ago)

      consent = described_class.grant_retrieve!(user:)

      expect(consent.id).not_to eq(share.id)
      expect(share.reload.created_at).to be_within(1.second).of(10.days.ago)
    end

    context 'when a concurrent grant wins the race' do
      let!(:existing) { create(:user_consent_veteran_status, user:, created_at: 10.days.ago) }

      before do
        calls = 0
        allow(described_class).to receive(:active).and_wrap_original do |original|
          calls += 1
          # Simulate a stale read on the first attempt so create! hits the partial index.
          calls == 1 ? described_class.none : original.call
        end
      end

      it 'retries and refreshes the existing consent' do
        consent = nil
        expect do
          ActiveRecord::Base.transaction do
            consent = described_class.grant_retrieve!(user:)
            described_class.count
          end
        end.not_to change { described_class.count }

        expect(consent.id).to eq(existing.id)
        expect(existing.reload.created_at).to be_within(1.minute).of(Time.zone.now)
        expect(described_class).to have_received(:active).twice
      end
    end
  end

  describe '#revoke!' do
    it 'marks the consent revoked and keeps the row' do
      consent = create(:user_consent_veteran_status, user:)

      expect { consent.revoke! }.not_to change { described_class.count }
      expect(consent.reload.is_revoked).to eq(true)
      expect(described_class.active).to be_empty
    end

    it 'revoking a share keeps the result and the retrieve consent' do
      result = create(:veteran_status_result, user:)
      retrieve = create(:user_consent_veteran_status, user:)
      share = create(:user_consent_veteran_status, :share, user:, target_app:)

      share.revoke!

      expect(share.reload.is_revoked).to eq(true)
      expect(retrieve.reload.is_revoked).to eq(false)
      expect(VeteranStatusResult.find_by(id: result.id)).to be_present
    end
  end
end
