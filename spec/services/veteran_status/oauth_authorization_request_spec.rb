require 'rails_helper'

RSpec.describe VeteranStatus::OauthAuthorizationRequest do
  describe '.generate' do
    subject(:request) { described_class.generate }

    it 'generates URL-safe random state, nonce and code verifier values' do
      expect(request.state).to match(/\A[A-Za-z0-9_-]{43}\z/)
      expect(request.nonce).to match(/\A[A-Za-z0-9_-]{43}\z/)
      expect(request.code_verifier).to match(/\A[A-Za-z0-9_-]{43}\z/)
    end

    it 'generates different values each time' do
      other = described_class.generate

      expect(other.state).not_to eq(request.state)
      expect(other.nonce).not_to eq(request.nonce)
      expect(other.code_verifier).not_to eq(request.code_verifier)
    end

    it 'uses distinct values for state, nonce and code verifier' do
      expect([request.state, request.nonce, request.code_verifier].uniq.size).to eq(3)
    end
  end

  describe '#code_challenge' do
    it 'is the unpadded URL-safe Base64 SHA-256 of the verifier (RFC 7636 appendix B)' do
      request = described_class.new(
        state: 'state',
        nonce: 'nonce',
        code_verifier: 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk',
      )

      expect(request.code_challenge).to eq('E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM')
    end
  end

  describe '#to_h and .from_h' do
    it 'round-trips through a session-friendly hash with string keys' do
      request = described_class.generate

      hash = request.to_h

      expect(hash.keys).to eq(%w[oauth_state nonce code_verifier])
      expect(described_class.from_h(hash)).to eq(request)
    end

    it 'accepts symbol keys' do
      request = described_class.generate

      expect(described_class.from_h(request.to_h.symbolize_keys)).to eq(request)
    end

    it 'returns nil for a missing or incomplete hash' do
      expect(described_class.from_h(nil)).to be_nil
      expect(described_class.from_h({})).to be_nil
      expect(described_class.from_h('oauth_state' => 'a', 'nonce' => 'b')).to be_nil
      expect(described_class.from_h('oauth_state' => 'a', 'nonce' => 'b', 'code_verifier' => ''))
        .to be_nil
      expect(described_class.from_h('state' => 'a', 'nonce' => 'b', 'code_verifier' => 'c'))
        .to be_nil
      expect(described_class.from_h('not a hash')).to be_nil
    end
  end

  describe '#state_matches?' do
    let(:request) { described_class.generate }

    it 'is true only for the exact state' do
      expect(request.state_matches?(request.state)).to eq(true)
      expect(request.state_matches?("#{request.state}x")).to eq(false)
      expect(request.state_matches?('')).to eq(false)
      expect(request.state_matches?(nil)).to eq(false)
      expect(request.state_matches?(['array'])).to eq(false)
    end
  end

  describe '#inspect' do
    it 'does not include the code verifier' do
      request = described_class.generate

      expect(request.inspect).not_to include(request.code_verifier)
      expect(request.to_s).not_to include(request.code_verifier)
    end
  end

  describe '#as_json' do
    it 'refuses to serialize, so the verifier never reaches JSON output' do
      expect { described_class.generate.to_json }.to raise_error(NotImplementedError)
    end
  end
end
