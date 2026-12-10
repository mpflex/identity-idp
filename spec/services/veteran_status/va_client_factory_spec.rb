require 'rails_helper'

RSpec.describe VeteranStatus::VaClientFactory do
  let(:mock_enabled) { true }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_mock_enabled)
      .and_return(mock_enabled)
  end

  context 'when the mock is enabled' do
    it 'builds the mock OAuth and service history clients' do
      expect(described_class.oauth_client).to be_a(VeteranStatus::Mock::OauthMockClient)
      expect(described_class.service_history_client)
        .to be_a(VeteranStatus::Mock::ServiceHistoryMockClient)
    end

    it 'forwards the clock' do
      checked_at = Time.zone.parse('2026-12-10T12:00:00Z')
      client = described_class.service_history_client(clock: -> { checked_at })

      token = VeteranStatus::Mock::VaScenarios.token_for('found')
      expect(client.fetch(access_token: token).checked_at).to eq(checked_at)
    end
  end

  context 'when the mock is disabled' do
    let(:mock_enabled) { false }

    it 'builds the Lighthouse clients' do
      expect(described_class.oauth_client).to be_a(VeteranStatus::LighthouseOauthClient)
      expect(described_class.service_history_client)
        .to be_a(VeteranStatus::LighthouseServiceHistoryClient)
    end
  end

  it 'reads only the mock flag, never the #509 confirmation flags' do
    expect(IdentityConfig.store).not_to receive(:va_lighthouse_confirmation_enabled)
    expect(IdentityConfig.store).not_to receive(:va_lighthouse_confirmation_mock_enabled)

    described_class.oauth_client
    described_class.service_history_client
  end

  it 'is mocked by default outside production, and not in production' do
    default = YAML.safe_load_file(
      Rails.root.join('config', 'application.yml.default'),
      aliases: true,
    )

    expect(default['va_lighthouse_verification_mock_enabled']).to eq(true)
    expect(default['production']['va_lighthouse_verification_mock_enabled']).to eq(false)
  end
end
