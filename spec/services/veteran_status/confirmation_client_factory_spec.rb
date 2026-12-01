require 'rails_helper'

RSpec.describe VeteranStatus::ConfirmationClientFactory do
  let(:status_url) { 'https://va.example.test/services/veteran-confirmation/v1/status' }
  let(:checked_at) { Time.zone.parse('2026-12-01T12:00:00Z') }
  let(:clock) { -> { checked_at } }
  let(:mock_enabled) { true }

  # Obviously fake PII
  let(:person) do
    {
      first_name: 'Fakefirstname',
      last_name: 'Fakelastname',
      birth_date: '1901-02-03',
      street_address_line1: '123 Fakestreet Way',
      city: 'Faketown',
      state: 'ZZ',
      zip_code: '99999-4321',
      country: 'USA',
    }
  end

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_mock_enabled)
      .and_return(mock_enabled)
  end

  describe '.build' do
    context 'when the mock is enabled' do
      let(:mock_enabled) { true }

      it 'returns the mock client' do
        expect(described_class.build).to be_a(VeteranStatus::Mock::ConfirmationMockClient)
      end

      it 'never reads va_lighthouse_confirmation_enabled' do
        expect(IdentityConfig.store).not_to receive(:va_lighthouse_confirmation_enabled)

        described_class.build
      end

      it 'forwards the clock' do
        stub_request(:any, /.*/).to_raise('no request should be made')

        expect(described_class.build(clock:).confirm(**person).checked_at).to eq(checked_at)
        expect(a_request(:any, /.*/)).not_to have_been_made
      end
    end

    context 'when the mock is disabled' do
      let(:mock_enabled) { false }

      before do
        allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_base_url)
          .and_return('https://va.example.test/services/veteran-confirmation/v1')
        allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_api_key)
          .and_return('test-api-key')
      end

      it 'returns the Lighthouse client' do
        expect(described_class.build).to be_a(VeteranStatus::LighthouseConfirmationClient)
      end

      it 'never reads va_lighthouse_confirmation_enabled' do
        expect(IdentityConfig.store).not_to receive(:va_lighthouse_confirmation_enabled)

        described_class.build
      end

      it 'forwards the clock' do
        stub_request(:post, status_url).to_return(
          status: 200,
          headers: { 'Content-Type' => 'application/json' },
          body: { veteran_status: 'confirmed' }.to_json,
        )

        result = described_class.build(clock:).confirm(**person)

        expect(result.status).to eq(:confirmed)
        expect(result.checked_at).to eq(checked_at)
        expect(a_request(:post, status_url)).to have_been_made.once
      end

      {
        va_lighthouse_confirmation_base_url: 'base url',
        va_lighthouse_confirmation_api_key: 'api key',
      }.each do |config_key, label|
        context "with a blank #{label}" do
          before do
            allow(IdentityConfig.store).to receive(config_key).and_return('')
            stub_request(:any, /.*/).to_raise('no request should be made')
          end

          it 'returns unexpected_error without a request' do
            result = described_class.build(clock:).confirm(**person)

            expect(result.status).to eq(:error)
            expect(result.reason).to eq('unexpected_error')
            expect(result.checked_at).to eq(checked_at)
            expect(a_request(:any, /.*/)).not_to have_been_made
          end
        end
      end
    end

    [
      [true, true, VeteranStatus::Mock::ConfirmationMockClient],
      [false, true, VeteranStatus::Mock::ConfirmationMockClient],
      [true, false, VeteranStatus::LighthouseConfirmationClient],
      [false, false, VeteranStatus::LighthouseConfirmationClient],
    ].each do |enabled, mock, expected_class|
      context "with enabled #{enabled} and mock_enabled #{mock}" do
        let(:mock_enabled) { mock }

        before do
          allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_enabled)
            .and_return(enabled)
        end

        it "returns #{expected_class.name.demodulize}" do
          expect(described_class.build).to be_a(expected_class)
        end
      end
    end
  end
end
