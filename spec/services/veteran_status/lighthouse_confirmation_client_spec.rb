require 'rails_helper'

RSpec.describe VeteranStatus::LighthouseConfirmationClient do
  let(:status_url) { 'https://va.example.test/services/veteran-confirmation/v1/status' }
  let(:status_path) { '/services/veteran-confirmation/v1/status' }
  let(:checked_at) { Time.zone.parse('2026-12-01T12:00:00Z') }
  let(:clock) { -> { checked_at } }
  let(:client_options) { {} }
  let(:client) { described_class.new(clock:, **client_options) }

  # Obviously fake PII
  let(:first_name) { 'Fakefirstname' }
  let(:middle_name) { 'Fakemiddlename' }
  let(:last_name) { 'Fakelastname' }
  let(:birth_date) { Date.new(1901, 2, 3) }
  let(:birth_date_string) { '1901-02-03' }
  let(:street) { '123 Fakestreet Way' }
  let(:city) { 'Faketown' }
  let(:zip_code) { '99999-4321' }

  let(:person) do
    {
      first_name:,
      middle_name:,
      last_name:,
      birth_date:,
      street_address_line1: street,
      city:,
      state: 'ZZ',
      zip_code:,
      country: 'USA',
    }
  end

  let(:expected_body) do
    {
      firstName: first_name,
      middleName: middle_name,
      lastName: last_name,
      birthDate: birth_date_string,
      streetAddressLine1: street,
      city:,
      state: 'ZZ',
      zipCode: zip_code,
      country: 'USA',
    }
  end

  def fixture(name)
    File.read(
      Rails.root.join(
        'spec', 'fixtures', 'va_lighthouse', 'veteran_confirmation',
        "#{name}.json"
      ),
    )
  end

  def stub_status(status: 200, body: fixture('confirmed'), content_type: 'application/json')
    stub_request(:post, status_url).to_return(
      status:,
      headers: { 'Content-Type' => content_type },
      body:,
    )
  end

  def confirm
    client.confirm(**person)
  end

  it_behaves_like 'a veteran status confirmation client' do
    before { stub_status }
  end

  describe '#confirm request' do
    it 'posts the exact JSON body with a JSON content type' do
      stub_status

      confirm

      expect(
        a_request(:post, status_url).with(
          body: expected_body.to_json,
          headers: { 'Content-Type' => 'application/json', 'Accept' => 'application/json' },
        ),
      ).to have_been_made.once
    end

    context 'when middle name is nil' do
      let(:middle_name) { nil }

      it 'omits middleName' do
        stub_status

        confirm

        expect(
          a_request(:post, status_url).with { |req| !JSON.parse(req.body).key?('middleName') },
        ).to have_been_made.once
        expect(
          a_request(:post, status_url).with(body: expected_body.except(:middleName).to_json),
        ).to have_been_made.once
      end
    end

    context 'when middle name is not given' do
      it 'omits middleName' do
        stub_status

        client.confirm(**person.except(:middle_name))

        expect(
          a_request(:post, status_url).with(body: expected_body.except(:middleName).to_json),
        ).to have_been_made.once
      end
    end

    context 'when birth date is a string' do
      let(:birth_date) { '1901-02-03' }

      it 'passes it through' do
        stub_status

        confirm

        expect(a_request(:post, status_url).with(body: expected_body.to_json))
          .to have_been_made.once
      end
    end

    context 'when street address line 2 is given' do
      it 'sends streetAddressLine2 after streetAddressLine1' do
        stub_status

        client.confirm(**person, street_address_line2: 'Apt 2')

        body = expected_body.to_a.insert(5, [:streetAddressLine2, 'Apt 2']).to_h
        expect(a_request(:post, status_url).with(body: body.to_json)).to have_been_made.once
      end
    end

    context 'when street address line 2 is nil' do
      it 'omits streetAddressLine2' do
        stub_status

        client.confirm(**person, street_address_line2: nil)

        expect(a_request(:post, status_url).with(body: expected_body.to_json))
          .to have_been_made.once
      end
    end

    it 'sends the configured apiKey header' do
      stub_status

      confirm

      expect(a_request(:post, status_url).with(headers: { 'apiKey' => 'test-api-key' }))
        .to have_been_made.once
    end

    context 'with an injected api key' do
      let(:client_options) { { api_key: 'injected-fake-key' } }

      it 'uses the injected key' do
        stub_status

        confirm

        expect(a_request(:post, status_url).with(headers: { 'apiKey' => 'injected-fake-key' }))
          .to have_been_made.once
      end
    end

    context 'with a trailing slash on the base url' do
      let(:client_options) do
        { base_url: 'https://va.example.test/services/veteran-confirmation/v1/' }
      end

      it 'still posts to the /v1/status path' do
        stub_status

        confirm

        expect(a_request(:post, status_url)).to have_been_made.once
      end
    end

    describe 'timeout' do
      def capture_timeout
        timeout = nil
        allow(Faraday).to receive(:new).and_wrap_original do |original, *args, **kwargs, &block|
          original.call(*args, **kwargs, &block).tap { |conn| timeout = conn.options.timeout }
        end
        stub_status
        confirm
        timeout
      end

      it 'applies the configured timeout' do
        expect(capture_timeout).to eq(5.0)
      end

      context 'with an injected timeout' do
        let(:client_options) { { timeout: 1.5 } }

        it 'applies the injected timeout' do
          expect(capture_timeout).to eq(1.5)
        end
      end
    end
  end

  describe '#confirm results' do
    context 'when VA confirms' do
      it 'is confirmed with the clock time and source' do
        stub_status(body: fixture('confirmed'))

        result = confirm

        expect(result).to be_a(VeteranStatus::ConfirmationResult)
        expect(result.status).to eq(:confirmed)
        expect(result.reason).to be_nil
        expect(result.checked_at).to eq(checked_at)
        expect(result.source).to eq(VeteranStatus::ConfirmationResult::SOURCE)
        expect(result.fields).to eq(is_veteran: true)
      end
    end

    context 'when VA does not find the person' do
      it 'is not confirmed' do
        stub_status(body: fixture('not_confirmed_person_not_found'))

        result = confirm

        expect(result.status).to eq(:not_confirmed)
        expect(result.reason).to eq('PERSON_NOT_FOUND')
        expect(result.fields).to eq(is_veteran: nil)
      end
    end

    context 'when a 200 has a text/html body' do
      it 'is an unexpected response' do
        stub_status(body: '<html>hello</html>', content_type: 'text/html')

        result = confirm

        expect(result.status).to eq(:error)
        expect(result.reason).to eq(VeteranStatus::ConfirmationResult::UNEXPECTED_RESPONSE_REASON)
      end
    end

    context 'when a 200 has invalid JSON' do
      it 'is invalid_json' do
        stub_status(body: '{;*[("')

        result = confirm

        expect(result.status).to eq(:error)
        expect(result.reason).to eq('invalid_json')
        expect(result.checked_at).to eq(checked_at)
      end
    end

    context 'when a 503 has invalid JSON' do
      it 'is server_error' do
        stub_status(status: 503, body: '{;*[("')

        expect(confirm.reason).to eq('server_error')
      end
    end

    context 'when VA returns 400' do
      it 'is bad_request' do
        stub_status(status: 400, body: fixture('error_bad_request'))

        result = confirm

        expect(result.status).to eq(:error)
        expect(result.reason).to eq('bad_request')
      end
    end

    context 'when VA returns 404' do
      it 'is an error, not a not-confirmed result' do
        stub_status(status: 404, body: fixture('error_not_found'))

        result = confirm

        expect(result.status).to eq(:error)
        expect(result.reason).to eq('not_found')
        expect(result.fields).to eq(is_veteran: nil)
      end
    end

    {
      401 => 'unauthorized',
      403 => 'forbidden',
      413 => 'client_error',
      415 => 'client_error',
      429 => 'rate_limited',
      500 => 'server_error',
      502 => 'server_error',
      503 => 'server_error',
    }.each do |status, reason|
      context "when VA returns #{status}" do
        it "is #{reason}" do
          stub_status(status:, body: { errors: [{ status: status.to_s }] }.to_json)

          result = confirm

          expect(result.status).to eq(:error)
          expect(result.reason).to eq(reason)
          expect(result.checked_at).to eq(checked_at)
        end
      end
    end

    context 'when the request times out' do
      it 'is timeout' do
        stub_request(:post, status_url).to_timeout

        expect(confirm.reason).to eq('timeout')
      end
    end

    context 'when the read times out' do
      it 'is timeout' do
        stub_request(:post, status_url).to_raise(Net::ReadTimeout)

        expect(confirm.reason).to eq('timeout')
      end
    end

    context 'when the open times out' do
      it 'is timeout' do
        stub_request(:post, status_url).to_raise(Net::OpenTimeout)

        expect(confirm.reason).to eq('timeout')
      end
    end

    context 'when the connection is refused' do
      it 'is connection_failed' do
        stub_request(:post, status_url).to_raise(Errno::ECONNREFUSED)

        expect(confirm.reason).to eq('connection_failed')
      end
    end

    context 'when there is an SSL error' do
      it 'is connection_failed' do
        stub_request(:post, status_url).to_raise(OpenSSL::SSL::SSLError)

        expect(confirm.reason).to eq('connection_failed')
      end
    end
  end

  describe 'never raising' do
    allowed_reasons = described_class::ERROR_REASONS +
                      [VeteranStatus::ConfirmationResult::UNEXPECTED_RESPONSE_REASON]

    {
      'timeout' => ->(stub) { stub.to_timeout },
      'read timeout' => ->(stub) { stub.to_raise(Net::ReadTimeout) },
      'connection refused' => ->(stub) { stub.to_raise(Errno::ECONNREFUSED) },
      'ssl error' => ->(stub) { stub.to_raise(OpenSSL::SSL::SSLError) },
      'generic faraday error' => ->(stub) { stub.to_raise(Faraday::Error) },
      '400' => ->(stub) { stub.to_return(status: 400, body: '{}') },
      '404' => ->(stub) { stub.to_return(status: 404, body: '{}') },
      '418' => ->(stub) { stub.to_return(status: 418, body: '') },
      '500' => ->(stub) { stub.to_return(status: 500, body: '') },
      'invalid json' => lambda { |stub|
        stub.to_return(status: 200, body: '{;', headers: { 'Content-Type' => 'application/json' })
      },
      'html' => lambda { |stub|
        stub.to_return(status: 200, body: '<p>', headers: { 'Content-Type' => 'text/html' })
      },
    }.each do |label, configure|
      it "returns an error result for #{label}" do
        configure.call(stub_request(:post, status_url))

        result = nil
        expect { result = confirm }.not_to raise_error
        expect(result.status).to eq(:error)
        expect(allowed_reasons).to include(result.reason)
      end
    end
  end

  describe 'not leaking PII or the api key' do
    let(:log_output) { StringIO.new }
    let(:sensitive_values) do
      [first_name, middle_name, last_name, birth_date_string, street, zip_code, 'test-api-key']
    end

    before do
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log_output))
    end

    def request_metric_lines
      log_output.string.lines.filter_map do |line|
        parsed = JSON.parse(line)
        parsed if parsed['name'] == 'request_metric.faraday'
      rescue JSON::ParserError
        nil
      end
    end

    def expect_no_leaks(result)
      combined = result.to_h.to_s + log_output.string
      sensitive_values.each do |value|
        expect(combined).not_to include(value)
      end
    end

    def expect_request_metric
      lines = request_metric_lines
      expect(lines.size).to eq(1)
      expect(lines.first['service']).to eq(described_class::SERVICE_NAME)
      expect(lines.first['path']).to eq(status_path)
    end

    it 'does not leak on a 400 that echoes the first name' do
      stub_status(
        status: 400,
        body: {
          errors: [{ title: 'Bad', detail: "Invalid firstName #{first_name}", status: '400' }],
        }.to_json,
      )

      result = confirm

      expect(result.reason).to eq('bad_request')
      expect_no_leaks(result)
      expect_request_metric
    end

    it 'does not leak on a timeout' do
      stub_request(:post, status_url).to_timeout

      result = confirm

      expect(result.reason).to eq('timeout')
      expect_no_leaks(result)
      expect_request_metric
    end

    it 'does not leak on a 200' do
      stub_status(body: fixture('confirmed'))

      result = confirm

      expect(result.status).to eq(:confirmed)
      expect_no_leaks(result)
      expect_request_metric
    end
  end

  describe 'blank configuration' do
    before do
      stub_request(:any, /.*/).to_raise('no request should be made')
    end

    context 'with a blank base url' do
      let(:client_options) { { base_url: '' } }

      it 'returns unexpected_error without a request' do
        result = confirm

        expect(result.status).to eq(:error)
        expect(result.reason).to eq('unexpected_error')
        expect(result.checked_at).to eq(checked_at)
        expect(a_request(:any, /.*/)).not_to have_been_made
      end
    end

    context 'with a blank api key' do
      let(:client_options) { { api_key: '' } }

      it 'returns unexpected_error without a request' do
        result = confirm

        expect(result.status).to eq(:error)
        expect(result.reason).to eq('unexpected_error')
        expect(a_request(:any, /.*/)).not_to have_been_made
      end
    end

    context 'with a nil api key' do
      let(:client_options) { { api_key: nil } }

      it 'returns unexpected_error without a request' do
        expect(confirm.reason).to eq('unexpected_error')
        expect(a_request(:any, /.*/)).not_to have_been_made
      end
    end
  end
end
