require 'rails_helper'

RSpec.describe UserConsentSts do
  let(:user) { create(:user) }

  describe 'associations' do
    it 'belongs to a user' do
      consent = described_class.new(user:, target_issuer: 'issuer', actor_issuer: 'actor')

      expect(consent.user).to eq(user)
    end
  end

  describe 'validations' do
    it 'requires a user' do
      consent = described_class.new(user: nil, target_issuer: 'issuer', actor_issuer: 'actor')

      expect(consent).not_to be_valid
      expect(consent.errors[:user]).to be_present
    end

    it 'requires target_issuer' do
      consent = described_class.new(user:, target_issuer: nil, actor_issuer: 'actor')

      expect(consent).not_to be_valid
      expect(consent.errors[:target_issuer]).to be_present
    end

    it 'requires actor_issuer' do
      consent = described_class.new(user:, target_issuer: 'issuer', actor_issuer: nil)

      expect(consent).not_to be_valid
      expect(consent.errors[:actor_issuer]).to be_present
    end

    it 'is valid with a user, target_issuer, and actor_issuer' do
      consent = described_class.new(user:, target_issuer: 'issuer', actor_issuer: 'actor')

      expect(consent).to be_valid
    end
  end

  describe 'uniqueness' do
    it 'enforces uniqueness of active user + target_issuer + actor_issuer at the database level' do
      target_issuer = 'issuer'
      actor_issuer = 'actor'
      described_class.create!(user:, target_issuer:, actor_issuer:)

      expect do
        described_class.create!(user:, target_issuer:, actor_issuer:)
      end.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'allows the same user for a different target_issuer' do
      described_class.create!(user:, target_issuer: 'app-a', actor_issuer: 'actor')

      expect do
        described_class.create!(user:, target_issuer: 'app-b', actor_issuer: 'actor')
      end.not_to raise_error
    end

    it 'allows the same user and target_issuer for a different actor_issuer' do
      described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor-a')

      expect do
        described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor-b')
      end.not_to raise_error
    end

    it 'allows a new active consent once the prior one for the same triple is revoked' do
      target_issuer = 'issuer'
      actor_issuer = 'actor'
      consent = described_class.create!(user:, target_issuer:, actor_issuer:)
      consent.update!(is_revoked: true)

      expect do
        described_class.create!(user:, target_issuer:, actor_issuer:)
      end.not_to raise_error
    end
  end

  describe '#unexpired?' do
    before do
      allow(IdentityConfig.store).to receive(:sts_consent_expiration_in_days).and_return(365)
    end

    it 'is true when consent is within the expiration window' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')

      expect(consent.unexpired?).to eq(true)
    end

    it 'is false when consent is older than the expiration window' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')
      consent.update!(created_at: 366.days.ago)

      expect(consent.unexpired?).to eq(false)
    end
  end

  describe '.unexpired' do
    before do
      allow(IdentityConfig.store).to receive(:sts_consent_expiration_in_days).and_return(365)
    end

    it 'includes consents within the expiration window' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')

      expect(described_class.unexpired).to eq([consent])
    end

    it 'excludes consents older than the expiration window' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')
      consent.update!(created_at: 366.days.ago)

      expect(described_class.unexpired).to be_empty
    end
  end

  describe '.active' do
    it 'includes non-revoked consents' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')

      expect(described_class.active).to eq([consent])
    end

    it 'excludes revoked consents' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')
      consent.update!(is_revoked: true)

      expect(described_class.active).to be_empty
    end
  end

  describe '.consent_valid?' do
    before do
      allow(IdentityConfig.store).to receive(:sts_consent_expiration_in_days).and_return(365)
    end

    it 'is false when no consent record exists' do
      expect(
        described_class.consent_valid?(user:, target_issuer: 'issuer', actor_issuer: 'actor'),
      ).to eq(false)
    end

    it 'is true when an unexpired, non-revoked consent exists' do
      described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')

      expect(
        described_class.consent_valid?(user:, target_issuer: 'issuer', actor_issuer: 'actor'),
      ).to eq(true)
    end

    it 'is false when the consent is expired' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')
      consent.update!(created_at: 366.days.ago)

      expect(
        described_class.consent_valid?(user:, target_issuer: 'issuer', actor_issuer: 'actor'),
      ).to eq(false)
    end

    it 'is false when the consent is revoked' do
      consent = described_class.create!(user:, target_issuer: 'issuer', actor_issuer: 'actor')
      consent.update!(is_revoked: true)

      expect(
        described_class.consent_valid?(user:, target_issuer: 'issuer', actor_issuer: 'actor'),
      ).to eq(false)
    end
  end
end
