require 'rails_helper'

RSpec.describe VeteranStatus::Mock::OauthMockClient do
  let(:client) { described_class.new }
  let(:authorization_request) { VeteranStatus::OauthAuthorizationRequest.generate }
  let(:scenarios) { VeteranStatus::Mock::VaScenarios }

  before { stub_request(:any, /.*/).to_raise('the mock must not make requests') }

  it_behaves_like 'a VA OAuth client'

  describe '#configured?' do
    it 'is true when test routes are enabled, since the mock VA page lives there' do
      allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(true)

      expect(client).to be_configured
    end

    it 'is false when test routes are disabled' do
      allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false)

      expect(client).not_to be_configured
    end
  end

  describe '#authorization_url' do
    it 'points at the mock VA consent page on this host, carrying only the state' do
      url = URI.parse(client.authorization_url(authorization_request))

      expect(url.host).to be_nil
      expect(url.path).to eq('/test/va_oauth/authorize')
      expect(Rack::Utils.parse_query(url.query)).to eq('state' => authorization_request.state)
    end

    it 'raises when not configured' do
      allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false)

      expect { client.authorization_url(authorization_request) }
        .to raise_error(VeteranStatus::LighthouseOauthClient::NotConfiguredError)
    end
  end

  describe '#form_action_origins' do
    it 'is empty, since the mock consent page is on this host' do
      expect(client.form_action_origins).to eq([])
    end
  end

  describe '#exchange_code' do
    def exchange(code)
      client.exchange_code(code:, authorization_request:)
    end

    %w[found no_service_history not_identifiable service_history_error].each do |scenario|
      it "issues a mock token for the #{scenario} scenario with every scope" do
        result = exchange(scenarios.code_for(scenario))

        expect(result).to be_success
        expect(result.access_token).to eq(scenarios.token_for(scenario))
        expect(result.scopes).to eq(VeteranStatus::LighthouseOauthClient::SCOPES)
      end
    end

    context 'when disability rating is enabled' do
      before do
        allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
          .and_return(true)
      end

      it 'includes the required rating scope' do
        expect(exchange(scenarios.code_for('found')).scopes).to eq(
          %w[openid veteran_status.read service_history.read disability_rating_summary.read],
        )
      end
    end

    it 'returns insufficient_scope for the missing_scope scenario' do
      expect(exchange(scenarios.code_for('missing_scope')).error_reason)
        .to eq('insufficient_scope')
    end

    it 'returns invalid_id_token for the invalid_id_token scenario' do
      expect(exchange(scenarios.code_for('invalid_id_token')).error_reason)
        .to eq('invalid_id_token')
    end

    it 'returns server_error for the token_error scenario' do
      expect(exchange(scenarios.code_for('token_error')).error_reason).to eq('server_error')
    end

    it 'returns bad_request for an unknown or blank code' do
      expect(exchange('real-looking-code').error_reason).to eq('bad_request')
      expect(exchange('').error_reason).to eq('bad_request')
      expect(exchange(nil).error_reason).to eq('bad_request')
    end

    it 'returns bad_request without an authorization request' do
      result = client.exchange_code(code: scenarios.code_for('found'), authorization_request: nil)

      expect(result.error_reason).to eq('bad_request')
    end

    it 'returns not_configured when test routes are disabled' do
      allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false)

      expect(exchange(scenarios.code_for('found')).error_reason).to eq('not_configured')
    end
  end

  describe '#revoke' do
    it 'accepts any present token' do
      expect(client.revoke(access_token: scenarios.token_for('found'))).to eq(true)
    end

    it 'is false for a blank token' do
      expect(client.revoke(access_token: '')).to eq(false)
      expect(client.revoke(access_token: nil)).to eq(false)
    end

    it 'is false when not configured, like the real client' do
      allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false)

      expect(client.revoke(access_token: scenarios.token_for('found'))).to eq(false)
    end
  end
end
