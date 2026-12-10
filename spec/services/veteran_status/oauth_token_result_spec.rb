require 'rails_helper'

RSpec.describe VeteranStatus::OauthTokenResult do
  let(:access_token) { 'fake-access-token-value' }

  describe '.success' do
    subject(:result) do
      described_class.success(access_token:, scopes: %w[openid service_history.read])
    end

    it 'is successful with the token and scopes' do
      expect(result.success?).to eq(true)
      expect(result.access_token).to eq(access_token)
      expect(result.scopes).to eq(%w[openid service_history.read])
      expect(result.error_reason).to be_nil
    end

    it 'reports whether a scope was granted' do
      expect(result.scope_granted?('service_history.read')).to eq(true)
      expect(result.scope_granted?('veteran_status.read')).to eq(false)
    end

    it 'freezes the scopes' do
      expect(result.scopes).to be_frozen
    end

    it 'never shows the access token in inspect, to_s or JSON' do
      expect(result.inspect).not_to include(access_token)
      expect(result.to_s).not_to include(access_token)
      expect(result.to_json).not_to include(access_token)
      expect(result.as_json).to eq(
        'success' => true,
        'scopes' => %w[openid service_history.read],
        'error_reason' => nil,
      )
      expect(result.inspect).to include('[REDACTED]')
    end

    it 'requires a token' do
      expect { described_class.success(access_token: '', scopes: []) }
        .to raise_error(ArgumentError)
    end
  end

  describe '.error' do
    subject(:result) { described_class.error(reason: 'timeout') }

    it 'is unsuccessful with a reason and no token' do
      expect(result.success?).to eq(false)
      expect(result.access_token).to be_nil
      expect(result.scopes).to eq([])
      expect(result.error_reason).to eq('timeout')
      expect(result.scope_granted?('openid')).to eq(false)
    end

    it 'rejects unknown reasons' do
      expect { described_class.error(reason: 'something_else') }.to raise_error(ArgumentError)
    end

    it 'accepts every listed reason' do
      described_class::ERROR_REASONS.each do |reason|
        expect(described_class.error(reason:).error_reason).to eq(reason)
      end
    end
  end
end
