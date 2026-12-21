require 'rails_helper'

RSpec.describe VeteranDisabilityRatingResult do
  let(:user) { create(:user) }
  let(:checked_at) { Time.zone.now.change(usec: 0) }
  let(:result) { build(:veteran_disability_rating_result, user:, checked_at:).result }
  let(:not_found) { VeteranStatus::DisabilityRatingResult.not_found(checked_at:) }

  def encryptor
    VeteranStatus::ResultEncryptor.new(padded_length: 256)
  end

  it { is_expected.to belong_to(:user).inverse_of(:veteran_disability_rating_result) }
  it { is_expected.to validate_presence_of(:user) }
  it { is_expected.to validate_presence_of(:encrypted_result) }
  it { is_expected.to validate_presence_of(:checked_at) }

  it 'requires the known source' do
    record = build(:veteran_disability_rating_result, source: 'unknown')

    expect(record).not_to be_valid
    expect(record.errors[:source]).to be_present
  end

  describe 'encrypted storage' do
    it 'round-trips the combined rating without retaining dropped fields' do
      record = create(:veteran_disability_rating_result, user:, checked_at:)

      expect(record.reload.result.combined_rating).to eq(70)
      expect(record.result).to be_found
      expect(record.result.checked_at).to eq(checked_at)
      plaintext = encryptor.decrypt(record.encrypted_result)
      expect(plaintext).not_to include('Service Connected', 'mock-icn', '2017-04-01', 'rating_id')
      expect(JSON.parse(plaintext)).to include('user_id' => user.id, 'kind' => 'disability_rating')
    end

    it 'keeps no-rating and not-found snapshots distinct, with the status encrypted too' do
      no_rating = create(:veteran_disability_rating_result, :no_rating, user:)
      expect(no_rating.reload.result).to be_found
      expect(no_rating.result.combined_rating).to be_nil

      missing = create(:veteran_disability_rating_result, :not_found)
      expect(missing.reload.result.status).to eq(:not_found)
      expect(missing.attributes.keys).not_to include('status', 'combined_rating')
      expect(missing.inspect).not_to include(missing.encrypted_result, 'not_found')
    end

    it 'requires an owner before encrypting' do
      expect { described_class.new.result = result }.to raise_error(ArgumentError)
    end

    it 'refuses to encrypt error results' do
      error = VeteranStatus::DisabilityRatingResult.error(reason: 'timeout', checked_at:)

      expect { described_class.new(user:).result = error }.to raise_error(ArgumentError)
    end

    it 'keeps every outcome and rating in the same bucket' do
      ratings = [0, 100, nil].map do |rating|
        VeteranStatus::DisabilityRatingResult.from_response_body(
          { 'data' => { 'attributes' => { 'combined_disability_rating' => rating } } },
          checked_at:,
        )
      end
      records = [*ratings, not_found].map { |value| described_class.new(user:, result: value) }

      expect(records.map { |record| record.encrypted_result.bytesize }.uniq)
        .to eq([encryptor.encrypt('{}').bytesize])
    end

    it 'reads after key rotation' do
      record = create(:veteran_disability_rating_result, user:)
      old_key = IdentityConfig.store.attribute_encryption_key
      allow(IdentityConfig.store).to receive(:attribute_encryption_key)
        .and_return('a-brand-new-32-byte-rotated-key!')
      allow(IdentityConfig.store).to receive(:attribute_encryption_key_queue)
        .and_return([{ 'key' => old_key }])

      expect(record.reload.result.combined_rating).to eq(70)
    end

    it 'rejects another user\'s ciphertext' do
      record = create(:veteran_disability_rating_result, user:)
      other = create(:veteran_disability_rating_result)
      record.update_column(:encrypted_result, other.encrypted_result)

      expect { record.reload.result }.to raise_error(Encryption::EncryptionError)
    end

    it 'rejects a status-result ciphertext even when it belongs to the same user' do
      record = create(:veteran_disability_rating_result, user:)
      status = create(:veteran_status_result, user:)
      record.update_column(:encrypted_result, status.encrypted_result)

      expect { record.reload.result }.to raise_error(Encryption::EncryptionError)
    end

    it 'rejects an invalid status, wrong purpose, or malformed payload without a cause' do
      record = create(:veteran_disability_rating_result, user:)
      payload = JSON.parse(encryptor.decrypt(record.encrypted_result))
      [
        'not json',
        '[]',
        payload.merge('status' => 'error'),
        payload.merge('kind' => 'service_history'),
        payload.merge('payload' => { 'combined_rating' => 45 }),
        payload.merge('payload' => { 'combined_rating' => 70, 'individual_ratings' => [] }),
        payload.merge('status' => 'not_found'),
      ].each do |values|
        record.encrypted_result = encryptor.encrypt(values.is_a?(String) ? values : values.to_json)
        expect { record.result }.to raise_error(Encryption::EncryptionError) { |error|
          expect(error.message).to eq('veteran disability rating result payload invalid')
          expect(error.cause).to be_nil
        }
      end
    end
  end

  describe '.record!' do
    before { UserConsentVeteranStatus.grant_retrieve!(user:) }

    it 'stores one latest result and updates the cached association' do
      expect(user.veteran_disability_rating_result).to be_nil
      record = described_class.record!(user:, result:)

      expect(record).to be_persisted
      expect(record.source).to eq(result.source)
      expect(record.checked_at).to eq(checked_at)
      expect(user.veteran_disability_rating_result).to equal(record)
      expect(record.reload.result.combined_rating).to eq(70)
    end

    it 'updates in place when a newer snapshot replaces the rating' do
      original = create(:veteran_disability_rating_result, user:, checked_at: 1.minute.ago)
      record = described_class.record!(user:, result: not_found)

      expect(record.id).to eq(original.id)
      expect(record.reload.result.status).to eq(:not_found)
      expect(described_class.where(user:).count).to eq(1)
    end

    it 'does not replace a usable result on errors' do
      original = create(:veteran_disability_rating_result, user:)
      attributes = original.attributes
      error = VeteranStatus::DisabilityRatingResult.error(reason: 'timeout', checked_at:)

      expect(described_class.record!(user:, result: error)).to be_nil
      expect(original.reload.attributes).to eq(attributes)
    end

    [0, 1].each do |seconds|
      it "does not replace a result checked #{seconds}s later" do
        original = create(
          :veteran_disability_rating_result, user:, checked_at: checked_at + seconds
        )
        attributes = original.attributes

        expect(described_class.record!(user:, result: not_found).id).to eq(original.id)
        expect(original.reload.attributes).to eq(attributes)
      end
    end

    it 'serializes with consent grants and removal using the user lock' do
      expect(User).to receive(:lock).with('FOR NO KEY UPDATE').and_call_original

      described_class.record!(user:, result:)
    end

    it 'checks consent after acquiring the user lock' do
      allow(VeteranStatus::UserLock).to receive(:acquire!).and_wrap_original do |original, owner|
        original.call(owner)
        UserConsentVeteranStatus.active.retrieve.where(user:).update_all(is_revoked: true)
      end

      expect(described_class.record!(user:, result:)).to be_nil
      expect(described_class.where(user:)).to be_empty
    end

    it 'retries a uniqueness conflict once inside a savepoint' do
      allow(described_class).to receive(:find_or_initialize_by)
        .and_raise(ActiveRecord::RecordNotUnique)

      expect { described_class.record!(user:, result:) }
        .to raise_error(ActiveRecord::RecordNotUnique)
      expect(described_class).to have_received(:find_or_initialize_by).twice
    end
  end
end
