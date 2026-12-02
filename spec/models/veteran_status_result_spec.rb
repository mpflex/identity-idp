require 'rails_helper'

RSpec.describe VeteranStatusResult do
  let(:user) { create(:user) }
  let(:checked_at) { Time.zone.now.change(usec: 0) }
  let(:confirmed_result) do
    VeteranStatus::ConfirmationResult.new(
      status: :confirmed,
      reason: nil,
      source: VeteranStatus::ConfirmationResult::SOURCE,
      checked_at:,
    )
  end
  let(:not_confirmed_result) do
    VeteranStatus::ConfirmationResult.new(
      status: :not_confirmed,
      reason: 'PERSON_NOT_FOUND',
      source: VeteranStatus::ConfirmationResult::SOURCE,
      checked_at:,
    )
  end
  let(:error_result) do
    VeteranStatus::ConfirmationResult.error(reason: 'timeout', checked_at:)
  end

  describe 'associations' do
    it { is_expected.to belong_to(:user).inverse_of(:veteran_status_result) }
  end

  describe 'user presence' do
    it { is_expected.to validate_presence_of(:user) }
  end

  describe 'validations' do
    it 'requires encrypted_result, source, and checked_at' do
      record = described_class.new(user:)

      expect(record).not_to be_valid
      expect(record.errors[:encrypted_result]).to be_present
      expect(record.errors[:source]).to be_present
      expect(record.errors[:checked_at]).to be_present
    end

    it 'is valid for a confirmed result' do
      expect(build(:veteran_status_result, user:)).to be_valid
    end

    it 'is valid for a not_confirmed result with a known reason' do
      expect(build(:veteran_status_result, :not_confirmed, user:)).to be_valid
    end

    it 'is valid for a not_confirmed result with the unrecognized reason' do
      record = build(
        :veteran_status_result,
        user:,
        result: {
          status: :not_confirmed,
          reason: VeteranStatus::ConfirmationResult::UNRECOGNIZED_REASON,
        },
      )

      expect(record).to be_valid
    end

    it 'is invalid for an error status' do
      record = build(:veteran_status_result, user:, result: { status: :error, reason: 'timeout' })

      expect(record).not_to be_valid
      expect(record.errors[:status]).to be_present
    end

    it 'is invalid for a not_confirmed reason outside the allowed list' do
      record = build(
        :veteran_status_result,
        user:,
        result: { status: :not_confirmed, reason: 'Fakename' },
      )

      expect(record).not_to be_valid
      expect(record.errors[:reason]).to be_present
    end

    it 'is invalid for a confirmed result with a reason' do
      record = build(
        :veteran_status_result,
        user:,
        result: { status: :confirmed, reason: 'PERSON_NOT_FOUND' },
      )

      expect(record).not_to be_valid
      expect(record.errors[:reason]).to be_present
    end
  end

  describe 'encrypted result at rest' do
    it 'stores the result encrypted and round-trips it' do
      record = create(:veteran_status_result, :not_confirmed, user:)

      expect(record.encrypted_result).to be_present
      %w[not_confirmed PERSON_NOT_FOUND status reason].each do |plaintext|
        expect(record.encrypted_result).not_to include(plaintext)
      end

      record.reload
      expect(record.result).to eq(status: :not_confirmed, reason: 'PERSON_NOT_FOUND')
      expect(record.status).to eq(:not_confirmed)
      expect(record.reason).to eq('PERSON_NOT_FOUND')
    end

    it 'keeps only status and reason, bound to the user_id' do
      record = create(
        :veteran_status_result,
        user:,
        result: { status: :confirmed, reason: nil, ssn: '900-00-0000' },
      )

      plaintext = VeteranStatus::ResultEncryptor.new.decrypt(record.encrypted_result)
      expect(plaintext).not_to include('900-00-0000')
      expect(JSON.parse(plaintext)).to eq(
        'user_id' => user.id, 'status' => 'confirmed', 'reason' => nil,
      )
      expect(record.reload.result.keys).to contain_exactly(:status, :reason)
    end

    it 'survives attribute_encryption_key rotation via the old-key queue' do
      record = create(:veteran_status_result, :not_confirmed, user:)
      old_key = IdentityConfig.store.attribute_encryption_key

      allow(IdentityConfig.store).to receive(:attribute_encryption_key)
        .and_return('a-brand-new-32-byte-rotated-key!')
      allow(IdentityConfig.store).to receive(:attribute_encryption_key_queue)
        .and_return([{ 'key' => old_key }])

      expect(record.reload.result).to eq(status: :not_confirmed, reason: 'PERSON_NOT_FOUND')
      encryptor = VeteranStatus::ResultEncryptor.new
      encryptor.decrypt(record.encrypted_result)
      expect(encryptor.stale?).to eq(true)
    end

    it 'requires user_id before assigning the result' do
      record = described_class.new

      expect { record.result = { status: :confirmed, reason: nil } }
        .to raise_error(ArgumentError)
    end

    it 'produces the same ciphertext length for every storable status and reason' do
      results = [{ status: :confirmed, reason: nil }] +
                described_class::STORABLE_REASONS.map { |r| { status: :not_confirmed, reason: r } }

      lengths = results.map do |values|
        record = described_class.new(user:)
        record.result = values
        record.encrypted_result.bytesize
      end

      expect(lengths.uniq.size).to eq(1)
      # 256-byte padded plaintext => AesEncryptorV2 output (IV, tag and fingerprint
      # included) of 380 bytes => strict Base64 of ceil(380 / 3) * 4 = 508 bytes.
      expect(lengths).to all(eq(508))
      expect(results.size).to eq(6)
    end

    it "raises when another user's ciphertext is copied onto the record" do
      record_a = create(:veteran_status_result, :not_confirmed, user:)
      record_b = create(:veteran_status_result, user: create(:user))

      record_b.update_column(:encrypted_result, record_a.encrypted_result)
      record_b.reload

      expect { record_b.result }.to raise_error(Encryption::EncryptionError)
      expect { record_b.status }.to raise_error(Encryption::EncryptionError)
    end

    it 'raises for a tampered ciphertext' do
      record = create(:veteran_status_result, user:)
      raw = Base64.strict_decode64(record.encrypted_result).dup
      raw.setbyte(raw.bytesize - 5, raw.getbyte(raw.bytesize - 5) ^ 0x01)
      record.encrypted_result = Base64.strict_encode64(raw)

      expect { record.result }.to raise_error(Encryption::EncryptionError)
    end

    context 'with a valid ciphertext of an invalid payload' do
      let(:record) { create(:veteran_status_result, user:) }

      [
        'not json',
        '[]',
        '"x"',
        '1',
      ].each do |plaintext|
        it "raises EncryptionError without leaking the plaintext for #{plaintext}" do
          record.update_column(
            :encrypted_result,
            VeteranStatus::ResultEncryptor.new.encrypt(plaintext),
          )
          record.reload

          expect { record.result }.to raise_error(Encryption::EncryptionError) { |error|
            expect(error.message).to eq('veteran status result payload invalid')
            expect(error.message).not_to include(plaintext)
            expect(error.cause).to be_nil
          }
        end
      end

      {
        'status is not a string' => -> { { user_id: user.id, status: 1 } },
        'reason is not a string' => -> { { user_id: user.id, status: 'not_confirmed', reason: 1 } },
      }.each do |description, payload|
        it "raises EncryptionError when #{description}" do
          plaintext = instance_exec(&payload).to_json
          record.update_column(
            :encrypted_result,
            VeteranStatus::ResultEncryptor.new.encrypt(plaintext),
          )
          record.reload

          expect { record.result }.to raise_error(Encryption::EncryptionError) { |error|
            expect(error.message).to eq('veteran status result payload invalid')
            expect(error.message).not_to include(plaintext)
            expect(error.cause).to be_nil
          }
        end
      end
    end

    it 'does not expose the ciphertext or decrypted values in #inspect' do
      record = create(:veteran_status_result, :not_confirmed, user:)

      inspected = record.inspect
      expect(inspected).not_to include(record.encrypted_result)
      %w[not_confirmed PERSON_NOT_FOUND].each do |value|
        expect(inspected).not_to include(value)
      end
    end
  end

  describe '.record!' do
    let!(:consent) { create(:user_consent_veteran_status, user:) }

    it 'creates one row for a confirmed result with source and checked_at from the result' do
      record = nil
      expect { record = described_class.record!(user:, result: confirmed_result) }
        .to change { described_class.count }.by(1)

      record.reload
      expect(record.user_id).to eq(user.id)
      expect(record.status).to eq(:confirmed)
      expect(record.reason).to be_nil
      expect(record.source).to eq(VeteranStatus::ConfirmationResult::SOURCE)
      expect(record.checked_at).to eq(checked_at)
    end

    it 'stores a not_confirmed result' do
      record = described_class.record!(user:, result: not_confirmed_result)

      expect(record.reload.result).to eq(status: :not_confirmed, reason: 'PERSON_NOT_FOUND')
    end

    it 'is a no-op for an error result' do
      expect(described_class.record!(user:, result: error_result)).to be_nil
      expect(described_class.count).to eq(0)
    end

    it 'leaves an existing row untouched for an error result' do
      existing = described_class.record!(user:, result: confirmed_result)
      ciphertext = existing.reload.encrypted_result
      updated_at = existing.updated_at

      expect { described_class.record!(user:, result: error_result) }
        .not_to change { described_class.count }

      existing.reload
      expect(existing.encrypted_result).to eq(ciphertext)
      expect(existing.status).to eq(:confirmed)
      expect(existing.checked_at).to eq(checked_at)
      expect(existing.updated_at).to eq(updated_at)
    end

    it 'updates the existing row in place when recording again' do
      first = described_class.record!(user:, result: confirmed_result).reload
      later = checked_at + 1.day
      second_result = not_confirmed_result.with(checked_at: later)

      second = nil
      travel_to(later) do
        expect { second = described_class.record!(user:, result: second_result) }
          .not_to change { described_class.count }
      end

      second.reload
      expect(second.id).to eq(first.id)
      expect(second.status).to eq(:not_confirmed)
      expect(second.checked_at).to eq(later)
      expect(second.created_at).to eq(first.created_at)
      expect(described_class.where(user_id: user.id).count).to eq(1)
    end

    context 'when a concurrent insert wins the race' do
      let!(:existing) do
        create(:veteran_status_result, :not_confirmed, user:, checked_at: checked_at - 1.minute)
      end

      before do
        calls = 0
        allow(described_class).to receive(:find_or_initialize_by)
          .and_wrap_original do |original, attrs|
            calls += 1
            # Simulate a stale read on the first attempt so save! hits the unique index.
            calls == 1 ? described_class.new(attrs) : original.call(attrs)
          end
      end

      it 'retries and updates the existing row' do
        record = described_class.record!(user:, result: confirmed_result)

        expect(record.id).to eq(existing.id)
        expect(record.reload.status).to eq(:confirmed)
        expect(described_class.count).to eq(1)
        expect(described_class).to have_received(:find_or_initialize_by).twice
      end

      it 'does not poison an outer transaction' do
        expect do
          ActiveRecord::Base.transaction do
            described_class.record!(user:, result: confirmed_result)
            described_class.count
          end
        end.not_to raise_error

        expect(existing.reload.status).to eq(:confirmed)
      end
    end

    it 'takes a row lock on the user' do
      expect(User).to receive(:lock).with('FOR NO KEY UPDATE').and_call_original

      described_class.record!(user:, result: confirmed_result)
    end

    it 'stores the result with active, unexpired retrieve consent' do
      expect(described_class.record!(user:, result: confirmed_result)).to be_persisted
      expect(described_class.where(user_id: user.id).count).to eq(1)
    end

    context 'without retrieve consent' do
      let!(:consent) { nil }

      it 'returns nil and stores nothing' do
        expect(described_class.record!(user:, result: confirmed_result)).to be_nil
        expect(described_class.count).to eq(0)
      end

      it 'does not count a share consent' do
        create(:user_consent_veteran_status, :share, user:)

        expect(described_class.record!(user:, result: confirmed_result)).to be_nil
        expect(described_class.count).to eq(0)
      end
    end

    it 'returns nil with revoked consent' do
      consent.revoke!

      expect(described_class.record!(user:, result: confirmed_result)).to be_nil
      expect(described_class.count).to eq(0)
    end

    it 'returns nil with expired consent' do
      consent.update!(created_at: (UserConsentVeteranStatus.consent_expiration + 1.day).ago)

      expect(described_class.record!(user:, result: confirmed_result)).to be_nil
      expect(described_class.count).to eq(0)
    end

    it 'stores nothing after grant then revoke' do
      UserConsentVeteranStatus.grant_retrieve!(user:)
      VeteranStatus::RevokeRetrieval.new(user:).call

      expect(described_class.record!(user:, result: confirmed_result)).to be_nil
      expect(described_class.count).to eq(0)
    end

    it "ignores another user's consent" do
      other = create(:user)
      consent.revoke!
      create(:user_consent_veteran_status, user: other)

      expect(described_class.record!(user:, result: confirmed_result)).to be_nil
    end

    it 'does not overwrite a newer result with an older one' do
      existing = described_class.record!(user:, result: confirmed_result).reload
      ciphertext = existing.encrypted_result
      updated_at = existing.updated_at

      older = not_confirmed_result.with(checked_at: checked_at - 1.day)
      returned = described_class.record!(user:, result: older)

      expect(returned.id).to eq(existing.id)
      existing.reload
      expect(existing.encrypted_result).to eq(ciphertext)
      expect(existing.status).to eq(:confirmed)
      expect(existing.checked_at).to eq(checked_at)
      expect(existing.updated_at).to eq(updated_at)
    end

    it 'does not overwrite a result with one checked at the same time' do
      existing = described_class.record!(user:, result: confirmed_result).reload
      ciphertext = existing.encrypted_result

      returned = described_class.record!(user:, result: not_confirmed_result)

      expect(returned.id).to eq(existing.id)
      expect(existing.reload.encrypted_result).to eq(ciphertext)
      expect(existing.status).to eq(:confirmed)
    end

    it 'updates the cached has_one association on the user' do
      expect(user.veteran_status_result).to be_nil

      record = described_class.record!(user:, result: confirmed_result)

      expect(user.veteran_status_result).to eq(record)
      expect(user.veteran_status_result).to equal(record)
    end

    it 'raises after a second RecordNotUnique' do
      create(:veteran_status_result, user:)
      allow(described_class).to receive(:find_or_initialize_by) do |attrs|
        described_class.new(attrs)
      end

      expect { described_class.record!(user:, result: confirmed_result) }
        .to raise_error(ActiveRecord::RecordNotUnique)
      expect(described_class).to have_received(:find_or_initialize_by).twice
    end
  end

  describe '#fields' do
    before { create(:user_consent_veteran_status, user:) }

    it 'matches ConfirmationResult#fields for confirmed' do
      record = described_class.record!(user:, result: confirmed_result)

      expect(record.fields).to eq(confirmed_result.fields)
      expect(record.fields).to eq(is_veteran: true)
    end

    it 'matches ConfirmationResult#fields for not_confirmed' do
      record = described_class.record!(user:, result: not_confirmed_result)

      expect(record.fields).to eq(not_confirmed_result.fields)
      expect(record.fields).to eq(is_veteran: nil)
    end
  end

  describe '#confirmed?' do
    it 'is true for confirmed' do
      expect(build(:veteran_status_result).confirmed?).to eq(true)
    end

    it 'is false for not_confirmed' do
      expect(build(:veteran_status_result, :not_confirmed).confirmed?).to eq(false)
    end
  end

  describe '#current?' do
    let(:verified_at) { 30.days.ago.change(usec: 0) }
    let(:profile) { create(:profile, :active, user:, verified_at:) }

    before do
      allow(IdentityConfig.store).to receive(:veteran_status_result_validity_in_days)
        .and_return(365)
    end

    it 'is false without an active profile' do
      record = build(:veteran_status_result, user:)

      expect(record.current?(active_profile: nil)).to eq(false)
    end

    it 'is false when the profile has no verified_at' do
      unverified = build(:profile, user:, verified_at: nil)
      record = build(:veteran_status_result, user:)

      expect(record.current?(active_profile: unverified)).to eq(false)
    end

    it 'is false when checked before verified_at' do
      record = build(:veteran_status_result, user:, checked_at: verified_at - 1.minute)

      expect(record.current?(active_profile: profile)).to eq(false)
    end

    it 'is false when checked exactly at verified_at' do
      record = build(:veteran_status_result, user:, checked_at: verified_at)

      expect(record.current?(active_profile: profile)).to eq(false)
    end

    it 'is false when checked after verified_at but older than the validity period' do
      old_profile = create(:profile, :active, user:, verified_at: 400.days.ago)
      record = build(:veteran_status_result, user:, checked_at: 366.days.ago)

      expect(record.current?(active_profile: old_profile)).to eq(false)
    end

    it 'is true when checked after verified_at and within the validity period' do
      record = build(:veteran_status_result, user:, checked_at: 1.day.ago)

      expect(record.current?(active_profile: profile)).to eq(true)
    end

    it "is false for another user's profile" do
      other_profile = create(:profile, :active, user: create(:user), verified_at:)
      record = build(:veteran_status_result, user:, checked_at: 1.day.ago)

      expect(record.current?(active_profile: other_profile)).to eq(false)
    end

    context 'at the validity boundary' do
      let(:verified_at) { 400.days.ago.change(usec: 0) }

      it 'is false when checked exactly validity_period ago' do
        freeze_time do
          record = build(
            :veteran_status_result, user:, checked_at: described_class.validity_period.ago
          )

          expect(record.current?(active_profile: profile)).to eq(false)
        end
      end

      it 'is true when checked one second inside the validity period' do
        freeze_time do
          record = build(
            :veteran_status_result,
            user:,
            checked_at: described_class.validity_period.ago + 1.second,
          )

          expect(record.current?(active_profile: profile)).to eq(true)
        end
      end
    end
  end

  describe '.validity_period' do
    it 'reads the validity period in days from config' do
      allow(IdentityConfig.store).to receive(:veteran_status_result_validity_in_days)
        .and_return(30)

      expect(described_class.validity_period).to eq(30.days)
    end
  end
end
