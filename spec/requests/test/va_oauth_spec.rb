require 'rails_helper'

RSpec.describe 'Test::VaOauth', type: :request do
  let(:state) { 'fake-state-value' }
  let(:callback_path) { VeteranStatus::Mock::OauthMockClient::CALLBACK_PATH }
  let(:scenarios) { VeteranStatus::Mock::VaScenarios }
  let(:mock_enabled) { true }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_mock_enabled)
      .and_return(mock_enabled)
  end

  describe 'GET /test/va_oauth/authorize' do
    it 'renders the mock VA consent page with every scenario' do
      get test_va_oauth_authorize_path(state:)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Mock VA')
      scenarios::SCENARIOS.each do |scenario|
        expect(response.body).to include(%(value="#{scenario}"))
      end
      expect(response.body).to include(state)
    end

    it 'escapes the state' do
      get test_va_oauth_authorize_path(state: '"><script>x</script>')

      expect(response.body).not_to include('<script>x')
    end

    it 'renders with a missing state' do
      get test_va_oauth_authorize_path

      expect(response).to have_http_status(:ok)
    end

    context 'when the mock is disabled' do
      let(:mock_enabled) { false }

      it 'is not found' do
        get test_va_oauth_authorize_path(state:)

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe 'POST /test/va_oauth/authorize' do
    it 'approves by redirecting to the callback with the scenario code and state' do
      post test_va_oauth_authorize_path,
           params: { state:, scenario: 'not_identifiable', decision: 'approve' }

      expect(response).to redirect_to(
        "#{callback_path}?#{{ code: scenarios.code_for('not_identifiable'), state: }.to_query}",
      )
    end

    it 'denies by redirecting to the callback with access_denied and state, like VA' do
      post test_va_oauth_authorize_path, params: { state:, scenario: 'found', decision: 'deny' }

      expect(response).to redirect_to(
        "#{callback_path}?#{{ error: 'access_denied', state: }.to_query}",
      )
    end

    it 'rejects an approval with an unknown or missing scenario instead of defaulting' do
      post test_va_oauth_authorize_path,
           params: { state:, scenario: 'nonsense', decision: 'approve' }
      expect(response).to have_http_status(:bad_request)

      post test_va_oauth_authorize_path, params: { state:, decision: 'approve' }
      expect(response).to have_http_status(:bad_request)
    end

    it 'rejects an unknown or missing decision instead of defaulting to approve' do
      post test_va_oauth_authorize_path, params: { state:, scenario: 'found', decision: 'maybe' }
      expect(response).to have_http_status(:bad_request)

      post test_va_oauth_authorize_path, params: { state:, scenario: 'found' }
      expect(response).to have_http_status(:bad_request)
    end

    it 'sends a non-string state back as blank' do
      post test_va_oauth_authorize_path,
           params: { state: { nested: 'x' }, scenario: 'found', decision: 'approve' }

      expect(response).to redirect_to(
        "#{callback_path}?#{{ code: scenarios.code_for('found'), state: '' }.to_query}",
      )
    end

    it 'only redirects to this host' do
      post test_va_oauth_authorize_path,
           params: {
             state:,
             scenario: 'found',
             decision: 'approve',
             redirect_uri: 'https://evil.example.test/',
           }

      expect(response.location).to start_with("http://www.example.com#{callback_path}?")
    end

    context 'when the mock is disabled' do
      let(:mock_enabled) { false }

      it 'is not found' do
        post test_va_oauth_authorize_path, params: { state:, decision: 'approve' }

        expect(response).to have_http_status(:not_found)
      end
    end

    context 'when test routes are disabled at runtime' do
      before { allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false) }

      it 'is not found' do
        post test_va_oauth_authorize_path,
             params: { state:, scenario: 'found', decision: 'approve' }

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe 'the mock round trip' do
    %w[no_disability_rating disability_rating_error].each do |scenario|
      it "carries #{scenario} from consent through token exchange to the rating client" do
        allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
          .and_return(true)
        authorization_request = VeteranStatus::OauthAuthorizationRequest.generate
        oauth_client = VeteranStatus::VaClientFactory.oauth_client

        get oauth_client.authorization_url(authorization_request)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(%(value="#{scenario}"))

        post test_va_oauth_authorize_path,
             params: { state: authorization_request.state, scenario:, decision: 'approve' }
        expect(response).to have_http_status(:redirect)
        callback = Rack::Utils.parse_query(URI.parse(response.location).query)
        expect(authorization_request.state_matches?(callback['state'])).to eq(true)

        token = oauth_client.exchange_code(code: callback['code'], authorization_request:)
        expect(token.scopes).to include('disability_rating_summary.read')
        client = VeteranStatus::VaClientFactory.verification_client
        expect(client.status(access_token: token.access_token)).to be_confirmed
        expect(client.service_history(access_token: token.access_token)).to be_found
        rating = client.disability_rating(access_token: token.access_token)
        if scenario == 'no_disability_rating'
          expect(rating).to be_found
          expect(rating.combined_rating).to be_nil
        else
          expect(rating.status).to eq(:error)
          expect(rating.error_reason).to eq('server_error')
        end
      end
    end

    it 'goes from the authorization URL through the page to a found service history' do
      authorization_request = VeteranStatus::OauthAuthorizationRequest.generate
      oauth_client = VeteranStatus::VaClientFactory.oauth_client

      get oauth_client.authorization_url(authorization_request)
      expect(response).to have_http_status(:ok)

      post test_va_oauth_authorize_path,
           params: { state: authorization_request.state, scenario: 'found', decision: 'approve' }
      callback = Rack::Utils.parse_query(URI.parse(response.location).query)
      expect(authorization_request.state_matches?(callback['state'])).to eq(true)

      token = oauth_client.exchange_code(code: callback['code'], authorization_request:)
      result = VeteranStatus::VaClientFactory.verification_client
        .fetch(access_token: token.access_token)

      expect(result).to be_found
      expect(result.episodes).not_to be_empty
    end
  end
end
