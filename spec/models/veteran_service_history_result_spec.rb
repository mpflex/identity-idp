require 'rails_helper'

RSpec.describe VeteranServiceHistoryResult do
  let(:user) { create(:user) }
  let(:checked_at) { Time.zone.now.change(usec: 0) }
  let(:result) { build(:veteran_service_history_result, user:, checked_at:).result }
  let(:not_found) { VeteranStatus::ServiceHistoryResult.not_found(checked_at:) }

  def encrypt(payload)
    VeteranStatus::ResultEncryptor.new(padded_length: 8192).encrypt(payload.to_json)
  end

  it { is_expected.to belong_to(:user).inverse_of(:veteran_service_history_result) }
  it { is_expected.to validate_presence_of(:user) }
  it { is_expected.to validate_presence_of(:encrypted_result) }
  it { is_expected.to validate_presence_of(:checked_at) }

  it 'requires the known source' do
    record = build(:veteran_service_history_result, source: 'unknown')

    expect(record).not_to be_valid
    expect(record.errors[:source]).to be_present
  end

  describe 'encrypted storage' do
    it 'round-trips normalized history without retaining dropped fields' do
      record = create(:veteran_service_history_result, user:, checked_at:)

      expect(record.reload.result.to_payload).to eq(result.to_payload)
      expect(record.result.status).to eq(:found)
      expect(record.result.checked_at).to eq(checked_at)
      expect(record.encrypted_result).not_to include('Army', 'Mockfirst', 'honorable')
      plaintext = VeteranStatus::ResultEncryptor.new.decrypt(record.encrypted_result)
      expect(plaintext).not_to include('Mockfirst', 'Mocklast', 'location', 'component_of_service')
      expect(JSON.parse(plaintext)).to include('user_id' => user.id, 'kind' => 'service_history')
    end

    it 'encrypts the status too, including a not-found snapshot' do
      record = create(:veteran_service_history_result, :not_found, user:)

      expect(record.reload.result.status).to eq(:not_found)
      expect(record.result.to_payload).to eq('episodes' => [], 'military_summary' => nil)
      expect(record.attributes.keys).not_to include('status')
      expect(record.inspect).not_to include(record.encrypted_result, 'not_found')
    end

    it 'requires an owner before encrypting' do
      expect { described_class.new.result = result }.to raise_error(ArgumentError)
    end

    it 'refuses to encrypt error results' do
      error = VeteranStatus::ServiceHistoryResult.error(reason: 'timeout', checked_at:)

      expect { described_class.new(user:).result = error }.to raise_error(ArgumentError)
    end

    it 'keeps found, empty, not-found and maximal envelopes in the same 8 KiB bucket' do
      attributes = {
        'branch_of_service' => 'A' * 32,
        'pay_grade' => 'W10',
        'start_date' => '1900-01-01',
        'end_date' => '2100-12-31',
        'discharge_status' => 'honorable-absence-of-negative-report',
        'deployments' => Array.new(10) do
          { 'start_date' => '1900-01-01', 'end_date' => '2100-12-31' }
        end,
      }
      maximal = VeteranStatus::ServiceHistoryResult.from_response_body(
        {
          'data' => Array.new(10) { { 'attributes' => attributes } },
          'military_summary' => VeteranStatus::ServiceHistoryResult::SUMMARY_FIELDS.values
            .index_with { (2 ** 31) - 1 },
        },
        checked_at:,
      )
      empty = build(:veteran_service_history_result, :empty, user:).result
      records = [result, empty, not_found, maximal].map do |history|
        described_class.new(user:, result: history)
      end

      expect(records.map { |record| record.encrypted_result.bytesize }.uniq.size).to eq(1)
      # Include user binding and the storage discriminator, not only the history's own JSON.
      expect(records.last.result.to_payload).to eq(maximal.to_payload)
      expect(records.last.encrypted_result.bytesize)
        .to eq(VeteranStatus::ResultEncryptor.new(padded_length: 8192).encrypt('{}').bytesize)
    end

    it 'reads after key rotation' do
      record = create(:veteran_service_history_result, user:)
      old_key = IdentityConfig.store.attribute_encryption_key
      allow(IdentityConfig.store).to receive(:attribute_encryption_key)
        .and_return('a-brand-new-32-byte-rotated-key!')
      allow(IdentityConfig.store).to receive(:attribute_encryption_key_queue)
        .and_return([{ 'key' => old_key }])

      expect(record.reload.result.to_payload).to eq(result.to_payload)
    end

    it 'rejects another user\'s ciphertext' do
      record = create(:veteran_service_history_result, user:)
      other = create(:veteran_service_history_result)
      record.update_column(:encrypted_result, other.encrypted_result)

      expect { record.reload.result }.to raise_error(Encryption::EncryptionError)
    end

    it 'rejects a status-result ciphertext even when it belongs to the same user' do
      record = create(:veteran_service_history_result, user:)
      status = create(:veteran_status_result, user:)
      record.update_column(:encrypted_result, status.encrypted_result)

      expect { record.reload.result }.to raise_error(Encryption::EncryptionError)
    end

    ['not json', '[]', '"sensitive text"'].each do |plaintext|
      it 'rejects malformed plaintext without retaining the parser error' do
        record = create(:veteran_service_history_result, user:)
        record.encrypted_result = VeteranStatus::ResultEncryptor.new(padded_length: 8192)
          .encrypt(plaintext)

        expect { record.result }.to raise_error(Encryption::EncryptionError) { |error|
          expect(error.message).to eq('veteran service history result payload invalid')
          expect(error.cause).to be_nil
        }
      end
    end

    it 'rejects an invalid status, wrong purpose, or malformed normalized payload' do
      record = create(:veteran_service_history_result, user:)
      payload = JSON.parse(VeteranStatus::ResultEncryptor.new.decrypt(record.encrypted_result))
      malformed = [
        payload.merge('status' => 'error'),
        payload.merge('kind' => 'other'),
        payload.merge('payload' => []),
        payload.merge('payload' => { 'episodes' => 'not a list', 'military_summary' => nil }),
        payload.merge('status' => 'not_found'),
        payload.merge('payload' => result.to_payload.merge('first_name' => 'synthetic name')),
      ]

      malformed.each do |values|
        record.encrypted_result = encrypt(values)
        expect { record.result }.to raise_error(Encryption::EncryptionError) { |error|
          expect(error.cause).to be_nil
          expect(error.message).to eq('veteran service history result payload invalid')
        }
      end
    end
  end

  describe '.record!' do
    before { UserConsentVeteranStatus.grant_retrieve!(user:) }

    it 'stores one latest result and updates the cached association' do
      expect(user.veteran_service_history_result).to be_nil
      record = described_class.record!(user:, result:)

      expect(record).to be_persisted
      expect(record.source).to eq(result.source)
      expect(record.checked_at).to eq(checked_at)
      expect(user.veteran_service_history_result).to equal(record)
      expect(record.reload.result.to_payload).to eq(result.to_payload)
    end

    it 'updates in place when a newer not-found snapshot replaces history' do
      original = create(:veteran_service_history_result, user:, checked_at: 1.minute.ago)
      record = described_class.record!(user:, result: not_found)

      expect(record.id).to eq(original.id)
      expect(record.reload.result.status).to eq(:not_found)
      expect(record.checked_at).to eq(checked_at)
      expect(described_class.where(user:).count).to eq(1)
    end

    it 'stores a valid empty history as found rather than not_found' do
      empty = build(:veteran_service_history_result, :empty, user:).result
      record = described_class.record!(user:, result: empty)

      expect(record.reload.result).to be_found
      expect(record.result.episodes).to be_empty
    end

    it 'does not replace a usable result on errors' do
      original = create(:veteran_service_history_result, user:)
      attributes = original.attributes
      error = VeteranStatus::ServiceHistoryResult.error(reason: 'timeout', checked_at:)

      expect(described_class.record!(user:, result: error)).to be_nil
      expect(original.reload.attributes).to eq(attributes)
    end

    [0, 1].each do |seconds|
      it 'does not replace a result checked at the same time or later' do
        original = create(:veteran_service_history_result, user:, checked_at: checked_at + seconds)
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

    it 'rejects absent, expired, revoked, share-only and another user\'s consent' do
      UserConsentVeteranStatus.where(user:).delete_all
      expect(described_class.record!(user:, result:)).to be_nil
      create(:user_consent_veteran_status, :share, user:)
      create(:user_consent_veteran_status)
      expect(described_class.record!(user:, result:)).to be_nil
      consent = create(:user_consent_veteran_status, user:)
      consent.update!(created_at: UserConsentVeteranStatus.consent_expiration.ago)
      expect(described_class.record!(user:, result:)).to be_nil
      consent.update!(created_at: Time.zone.now, is_revoked: true)
      expect(described_class.record!(user:, result:)).to be_nil
    end

    it 'retries a uniqueness conflict inside a savepoint' do
      existing = create(:veteran_service_history_result, user:, checked_at: 1.minute.ago)
      calls = 0
      allow(described_class).to receive(:find_or_initialize_by)
        .and_wrap_original do |original, attrs|
          calls += 1
          calls == 1 ? described_class.new(attrs) : original.call(attrs)
        end

      ActiveRecord::Base.transaction do
        expect(described_class.record!(user:, result:).id).to eq(existing.id)
        expect(described_class.count).to eq(1)
      end
      expect(described_class).to have_received(:find_or_initialize_by).twice
    end

    it 'does not retry uniqueness conflicts indefinitely' do
      allow(described_class).to receive(:find_or_initialize_by).and_raise(ActiveRecord::RecordNotUnique)

      expect { described_class.record!(user:, result:) }.to raise_error(ActiveRecord::RecordNotUnique)
      expect(described_class).to have_received(:find_or_initialize_by).twice
    end
  end
end
