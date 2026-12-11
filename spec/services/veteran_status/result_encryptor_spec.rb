require 'rails_helper'

RSpec.describe VeteranStatus::ResultEncryptor do
  subject(:encryptor) { described_class.new }

  let(:plaintext) { { user_id: 1, status: 'not_confirmed', reason: 'PERSON_NOT_FOUND' }.to_json }

  describe '#encrypt' do
    it 'returns strict Base64 that does not contain the plaintext' do
      ciphertext = encryptor.encrypt(plaintext)

      expect { Base64.strict_decode64(ciphertext) }.not_to raise_error
      expect(Base64.strict_encode64(Base64.strict_decode64(ciphertext))).to eq(ciphertext)
      %w[not_confirmed PERSON_NOT_FOUND status reason user_id].each do |value|
        expect(ciphertext).not_to include(value)
        expect(Base64.strict_decode64(ciphertext)).not_to include(value)
      end
    end

    it 'produces the same length for plaintexts of different lengths' do
      short = encryptor.encrypt('{}')
      long = encryptor.encrypt('x' * described_class::PADDED_LENGTH)

      expect(short.bytesize).to eq(long.bytesize)
    end

    it 'produces a fixed 508-byte ciphertext' do
      # 256-byte padded plaintext => AesEncryptorV2 output (IV, tag and fingerprint
      # included) of 380 bytes => strict Base64 of ceil(380 / 3) * 4 = 508 bytes.
      expect(encryptor.encrypt('{}').bytesize).to eq(508)
    end

    it 'raises ArgumentError when the plaintext exceeds the padded length' do
      expect { encryptor.encrypt('x' * (described_class::PADDED_LENGTH + 1)) }
        .to raise_error(ArgumentError)
    end

    it 'uses a random IV so repeated encryptions differ' do
      expect(encryptor.encrypt(plaintext)).not_to eq(encryptor.encrypt(plaintext))
    end
  end

  describe 'a larger fixed bucket' do
    subject(:encryptor) { described_class.new(padded_length: 8192) }

    it 'round-trips a history-sized payload with fixed ciphertext length' do
      long = 'x' * 8192

      expect(encryptor.decrypt(encryptor.encrypt(long))).to eq(long)
      expect(encryptor.encrypt('{}').bytesize).to eq(encryptor.encrypt(long).bytesize)
    end

    it 'rejects a payload beyond its bucket' do
      expect { encryptor.encrypt('x' * 8193) }.to raise_error(ArgumentError)
    end

    it 'does not change the default bucket or existing ciphertexts' do
      original = described_class.new
      ciphertext = original.encrypt(plaintext)

      expect(ciphertext.bytesize).to eq(508)
      expect(encryptor.decrypt(ciphertext)).to eq(plaintext)
    end
  end

  describe '#decrypt' do
    it 'round-trips and strips the padding' do
      expect(encryptor.decrypt(encryptor.encrypt(plaintext))).to eq(plaintext)
      expect(encryptor.stale?).to eq(false)
    end

    it 'raises EncryptionError for invalid Base64' do
      expect { encryptor.decrypt('not base64!') }.to raise_error(Encryption::EncryptionError)
    end

    it 'raises EncryptionError for a tampered ciphertext' do
      raw = Base64.strict_decode64(encryptor.encrypt(plaintext)).dup
      raw.setbyte(raw.bytesize - 5, raw.getbyte(raw.bytesize - 5) ^ 0x01)

      expect { encryptor.decrypt(Base64.strict_encode64(raw)) }
        .to raise_error(Encryption::EncryptionError)
    end

    it 'raises EncryptionError when no key works' do
      ciphertext = encryptor.encrypt(plaintext)
      allow(IdentityConfig.store).to receive(:attribute_encryption_key)
        .and_return('a-brand-new-32-byte-rotated-key!')
      allow(IdentityConfig.store).to receive(:attribute_encryption_key_queue).and_return([])

      expect { described_class.new.decrypt(ciphertext) }
        .to raise_error(Encryption::EncryptionError)
    end

    it 'resets stale? to false when no key works' do
      ciphertext = encryptor.encrypt(plaintext)
      allow(IdentityConfig.store).to receive(:attribute_encryption_key)
        .and_return('a-brand-new-32-byte-rotated-key!')
      allow(IdentityConfig.store).to receive(:attribute_encryption_key_queue)
        .and_return([{ 'key' => 'some-other-old-32-byte-key-value' }])

      rotated = described_class.new
      expect { rotated.decrypt(ciphertext) }.to raise_error(Encryption::EncryptionError)
      expect(rotated.stale?).to eq(false)
    end

    it 'resets stale? to false when the ciphertext does not decode' do
      ciphertext = encryptor.encrypt(plaintext)
      old_key = IdentityConfig.store.attribute_encryption_key
      allow(IdentityConfig.store).to receive(:attribute_encryption_key)
        .and_return('a-brand-new-32-byte-rotated-key!')
      allow(IdentityConfig.store).to receive(:attribute_encryption_key_queue)
        .and_return([{ 'key' => old_key }])

      rotated = described_class.new
      rotated.decrypt(ciphertext)
      expect(rotated.stale?).to eq(true)

      expect { rotated.decrypt('not base64!') }.to raise_error(Encryption::EncryptionError)
      expect(rotated.stale?).to eq(false)
    end

    it 'raises EncryptionError when the fingerprint does not verify' do
      ciphertext = encryptor.encrypt(plaintext)
      allow(Pii::Fingerprinter).to receive(:verify).and_return(false)

      expect { described_class.new.decrypt(ciphertext) }
        .to raise_error(Encryption::EncryptionError)
    end

    it 'decrypts a value encrypted under an old queued key and marks it stale' do
      ciphertext = encryptor.encrypt(plaintext)
      old_key = IdentityConfig.store.attribute_encryption_key
      allow(IdentityConfig.store).to receive(:attribute_encryption_key)
        .and_return('a-brand-new-32-byte-rotated-key!')
      allow(IdentityConfig.store).to receive(:attribute_encryption_key_queue)
        .and_return([{ 'key' => 'some-other-old-32-byte-key-value' }, { 'key' => old_key }])

      rotated = described_class.new
      expect(rotated.decrypt(ciphertext)).to eq(plaintext)
      expect(rotated.stale?).to eq(true)
    end
  end
end
