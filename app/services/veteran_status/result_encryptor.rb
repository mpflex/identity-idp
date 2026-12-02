# frozen_string_literal: true

module VeteranStatus
  # Encrypts the small JSON payload stored in VeteranStatusResult#encrypted_result.
  #
  # - Uses Encryption::Encryptors::AesEncryptorV2 (AES-256-GCM plus an HMAC fingerprint that
  #   is verified on decrypt), which AesCipher recommends for new code over the legacy cipher
  #   behind AttributeEncryptor.
  # - Reuses the attribute encryption keys: encrypts with attribute_encryption_key and
  #   decrypts with the current key, then each attribute_encryption_key_queue entry. stale?
  #   is true when an old key was needed.
  # - Pads the plaintext to PADDED_LENGTH bytes with trailing spaces, because AES-GCM keeps
  #   the plaintext length and the length would otherwise reveal the status.
  # - Returns strict Base64 because the column is text.
  #
  # AesCipherV2 fixes its associated data to 'PII', so the ciphertext is not bound to a row.
  # Callers must include and verify an owner identifier inside the plaintext.
  class ResultEncryptor
    PADDED_LENGTH = 256
    PADDING = ' '

    def initialize
      @encryptor = Encryption::Encryptors::AesEncryptorV2.new
      @stale = false
    end

    # @param [String] plaintext at most PADDED_LENGTH bytes, with no trailing spaces
    # @return [String] strict Base64 ciphertext
    def encrypt(plaintext)
      Base64.strict_encode64(encryptor.encrypt(pad(plaintext), current_key))
    end

    # @param [String] ciphertext strict Base64 from #encrypt
    # @return [String] the unpadded plaintext
    # @raise [Encryption::EncryptionError] if no key decrypts and verifies the payload
    def decrypt(ciphertext)
      @stale = false
      decoded = decode(ciphertext)
      all_keys.each do |key|
        plaintext = try_decrypt_with_key(decoded, key)
        next if plaintext.nil?

        @stale = key != current_key
        return unpad(plaintext)
      end
      raise Encryption::EncryptionError, 'unable to decrypt veteran status result with any key'
    end

    def stale?
      @stale
    end

    private

    attr_reader :encryptor

    def pad(plaintext)
      padding = PADDED_LENGTH - plaintext.bytesize
      raise ArgumentError, "plaintext exceeds #{PADDED_LENGTH} bytes" if padding.negative?

      plaintext + (PADDING * padding)
    end

    def unpad(plaintext)
      plaintext.sub(/ +\z/, '')
    end

    def decode(ciphertext)
      Base64.strict_decode64(ciphertext.to_s)
    rescue ArgumentError
      raise Encryption::EncryptionError, 'ciphertext invalid'
    end

    # AesEncryptorV2 returns nil when the fingerprint fails and the cipher raises on a wrong
    # key. Both mean "try the next key".
    def try_decrypt_with_key(decoded, key)
      encryptor.decrypt(decoded, key)
    rescue Encryption::EncryptionError
      nil
    end

    def current_key
      IdentityConfig.store.attribute_encryption_key
    end

    def all_keys
      [current_key, *IdentityConfig.store.attribute_encryption_key_queue.map { |h| h['key'] }]
    end
  end
end
