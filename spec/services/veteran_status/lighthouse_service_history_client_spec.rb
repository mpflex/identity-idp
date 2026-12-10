require 'rails_helper'

RSpec.describe VeteranStatus::LighthouseServiceHistoryClient do
  let(:base_url) { 'https://va.example.test/services/veteran_verification/v2' }
  let(:service_history_url) { "#{base_url}/service_history" }
  let(:access_token) { 'fake-va-access-token' }
  let(:checked_at) { Time.zone.parse('2026-12-10T12:00:00Z') }
  let(:clock) { -> { checked_at } }
  let(:client_options) { {} }
  let(:client) { described_class.new(clock:, **client_options) }

  def fixture(name)
    File.read(
      Rails.root.join('spec', 'fixtures', 'va_lighthouse', 'service_history', "#{name}.json"),
    )
  end

  def stub_service_history(status: 200, body: fixture('found'), content_type: 'application/json')
    stub_request(:get, service_history_url).to_return(
      status:,
      headers: { 'Content-Type' => content_type },
      body:,
    )
  end

  def fetch
    client.fetch(access_token:)
  end

  it_behaves_like 'a VA service history client' do
    before { stub_service_history }
  end

  describe 'default configuration' do
    it 'reads the VA API base URL from IdentityConfig' do
      stub_service_history

      expect(described_class.new.fetch(access_token:)).to be_found
    end
  end

  describe '#fetch' do
    it 'gets service history with the bearer token' do
      stub_service_history

      fetch

      expect(
        a_request(:get, service_history_url).with(
          headers: {
            'Authorization' => "Bearer #{access_token}",
            'Accept' => 'application/json',
          },
        ),
      ).to have_been_made.once
    end

    it 'sends no query or body, since VA identifies the veteran from the token' do
      stub_service_history

      fetch

      expect(
        a_request(:get, service_history_url).with { |req| req.uri.query.nil? && req.body.blank? },
      ).to have_been_made.once
    end

    it 'returns the normalized result at the clock time' do
      stub_service_history

      result = fetch

      expect(result).to be_found
      expect(result.checked_at).to eq(checked_at)
      expect(result.episodes.first.pay_grade).to eq('E07')
      expect(result.military_summary.regular_active_duty_days).to eq(444)
    end

    it 'tolerates a trailing slash on the base URL' do
      stub_service_history
      client = described_class.new(clock:, base_url: "#{base_url}/")

      expect(client.fetch(access_token:)).to be_found
    end

    it 'returns found with no episodes for an empty list' do
      stub_service_history(body: fixture('empty'))

      result = fetch

      expect(result).to be_found
      expect(result.episodes).to eq([])
    end

    it 'returns not_found when VA cannot identify the veteran (404)' do
      stub_service_history(status: 404, body: fixture('not_found'))

      result = fetch

      expect(result.status).to eq(:not_found)
      expect(result.checked_at).to eq(checked_at)
    end

    it 'returns not_found for a top-level not-identifiable 404 body' do
      stub_service_history(
        status: 404,
        body: { title: 'Veteran not identifiable.', status: '404' }.to_json,
      )

      expect(fetch.status).to eq(:not_found)
    end

    {
      "the gateway's wrong-URI body" => {
        errors: [{ title: 'Not Found', detail: 'Incorrect URI, resource not found' }],
      }.to_json,
      'an empty errors list' => '{"errors":[]}',
      'an off-shape JSON body' => '{"message":"nope"}',
    }.each do |description, body|
      it "returns a not_found error, not a not-identified veteran, for a 404 with #{description}" do
        stub_service_history(status: 404, body:)

        result = fetch

        expect(result.status).to eq(:error)
        expect(result.error_reason).to eq('not_found')
      end
    end

    it 'returns a not_found error for a 404 with an HTML body' do
      stub_service_history(status: 404, body: '<html>Not Found</html>', content_type: 'text/html')

      expect(fetch.error_reason).to eq('not_found')
    end

    it 'returns a not_found error for a 404 whose JSON does not parse' do
      stub_service_history(status: 404, body: '{not json')

      expect(fetch.error_reason).to eq('not_found')
    end

    it 'returns unexpected_response for a 200 that is not JSON' do
      stub_service_history(body: '<html>maintenance</html>', content_type: 'text/html')

      expect(fetch.error_reason).to eq('unexpected_response')
    end

    {
      400 => 'bad_request',
      401 => 'unauthorized',
      403 => 'forbidden',
      413 => 'client_error',
      429 => 'rate_limited',
      500 => 'server_error',
      502 => 'server_error',
      503 => 'server_error',
      504 => 'server_error',
    }.each do |status, reason|
      it "returns #{reason} for #{status}" do
        stub_service_history(status:, body: '{"errors":[]}')

        result = fetch

        expect(result.status).to eq(:error)
        expect(result.error_reason).to eq(reason)
      end
    end

    it 'returns timeout on a timeout' do
      stub_request(:get, service_history_url).to_timeout

      expect(fetch.error_reason).to eq('timeout')
    end

    it 'returns connection_failed when VA is unreachable' do
      stub_request(:get, service_history_url).to_raise(Faraday::ConnectionFailed.new('refused'))

      expect(fetch.error_reason).to eq('connection_failed')
    end

    it 'returns invalid_json for a body that is not JSON' do
      stub_service_history(body: 'not json')

      expect(fetch.error_reason).to eq('invalid_json')
    end

    it 'returns unexpected_response for JSON that is not a service history' do
      stub_service_history(body: '{"unexpected":true}')

      expect(fetch.error_reason).to eq('unexpected_response')
    end

    it 'returns missing_token without a request for a blank token' do
      expect(client.fetch(access_token: '').error_reason).to eq('missing_token')
      expect(client.fetch(access_token: nil).error_reason).to eq('missing_token')
      expect(a_request(:any, /va\.example\.test/)).not_to have_been_made
    end

    context 'when not configured' do
      let(:client_options) { { base_url: '' } }

      it 'returns not_configured without a request' do
        expect(fetch.error_reason).to eq('not_configured')
        expect(a_request(:any, /va\.example\.test/)).not_to have_been_made
      end
    end

    it 'never puts the token into a result' do
      stub_service_history(status: 401, body: { error: access_token }.to_json)

      result = fetch

      expect(result.inspect).not_to include(access_token)
      expect(result.to_payload.to_json).not_to include(access_token)
    end

    it 'never logs the token' do
      stub_service_history
      log = StringIO.new
      logger = ActiveSupport::Logger.new(log)
      allow(Rails).to receive(:logger).and_return(logger)

      fetch

      expect(log.string).not_to include(access_token)
    end
  end
end
