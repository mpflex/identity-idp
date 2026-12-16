# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DocAuth::Incode::Requests::SessionStartRequest do
  let(:incode_api_key) { 'test-incode-api-key' }
  let(:incode_api_url) { 'https://fake-incode-api.test/0' }
  let(:incode_flow_id) { 'test-flow-id' }
  let(:incode_request_timeout_in_seconds) { 10 }
  let(:document_capture_session_uuid) { 'dcs-uuid-1234' }
  let(:user_uuid) { 'user-uuid-5678' }
  let(:endpoint) { "#{incode_api_url}/omni/start" }

  subject(:request) do
    described_class.new(
      document_capture_session_uuid:,
      user_uuid:,
    )
  end

  before do
    allow(IdentityConfig.store).to receive_messages(
      incode_api_key:,
      incode_api_url:,
      incode_flow_id:,
      incode_request_timeout_in_seconds:,
    )
  end

  describe '#fetch' do
    context 'when the request succeeds with a session token' do
      before do
        stub_request(:post, endpoint)
          .with(
            headers: {
              'Accept' => 'application/json',
              'Content-Type' => 'application/json',
              'api-version' => '1.0',
              'x-api-key' => incode_api_key,
            },
            body: {
              countryCode: 'ALL',
              configurationId: incode_flow_id,
              externalCustomerId: user_uuid,
              customFields: {
                externalId: document_capture_session_uuid,
                externalCustomerId: user_uuid,
              },
            }.to_json,
          )
          .to_return(
            status: 200,
            headers: { 'Content-Type' => 'application/json' },
            body: {
              token: 'incode-jwt-token',
              interviewId: 'interview-123',
            }.to_json,
          )
      end

      it 'returns a successful hash with token and interview_id' do
        result = request.fetch

        expect(result).to eq(
          success: true,
          token: 'incode-jwt-token',
          interview_id: 'interview-123',
        )
      end
    end

    context 'when the response is missing a token' do
      before do
        stub_request(:post, endpoint).to_return(
          status: 200,
          headers: { 'Content-Type' => 'application/json' },
          body: { interviewId: 'interview-123' }.to_json,
        )
      end

      it 'returns a failure hash' do
        expect(NewRelic::Agent).to receive(:notice_error).with(an_instance_of(DocAuth::RequestError))

        result = request.fetch

        expect(result[:success]).to eq(false)
        expect(result[:errors]).to eq(network: true)
      end
    end

    context 'when the API returns a non-200 status' do
      before do
        stub_request(:post, endpoint).to_return(status: 500, body: 'Internal Server Error')
      end

      it 'returns a failure hash' do
        expect(NewRelic::Agent).to receive(:notice_error).with(an_instance_of(DocAuth::RequestError))

        result = request.fetch

        expect(result[:success]).to eq(false)
        expect(result[:errors]).to eq(network: true)
      end
    end

    context 'when Faraday raises a connection error' do
      before do
        stub_request(:post, endpoint).to_timeout
      end

      it 'returns a failure hash' do
        expect(NewRelic::Agent).to receive(:notice_error)

        result = request.fetch

        expect(result[:success]).to eq(false)
        expect(result[:errors]).to eq(network: true)
      end
    end
  end
end
