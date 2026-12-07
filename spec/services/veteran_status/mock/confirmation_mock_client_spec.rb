require 'rails_helper'

RSpec.describe VeteranStatus::Mock::ConfirmationMockClient do
  let(:checked_at) { Time.zone.parse('2026-12-01T12:00:00Z') }
  let(:clock) { -> { checked_at } }
  let(:client) { described_class.new(clock:) }

  # Obviously fake PII
  let(:first_name) { 'Fakefirstname' }
  let(:middle_name) { 'Fakemiddlename' }
  let(:last_name) { 'Fakelastname' }
  let(:birth_date) { '1901-02-03' }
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

  def confirm(**overrides)
    client.confirm(**person, **overrides)
  end

  def fixture_result(name)
    body = JSON.parse(
      File.read(
        Rails.root.join(
          'spec', 'fixtures', 'va_lighthouse', 'veteran_confirmation',
          "#{name}.json"
        ),
      ),
    )
    VeteranStatus::ConfirmationResult.from_response_body(body, checked_at:)
  end

  not_confirmed_triggers = {
    described_class::PERSON_NOT_FOUND_LAST_NAME => 'PERSON_NOT_FOUND',
    described_class::NOT_TITLE_38_LAST_NAME => 'NOT_TITLE_38',
    described_class::MORE_RESEARCH_LAST_NAME => 'MORE_RESEARCH_REQUIRED',
    described_class::NOT_CONFIRMED_ERROR_LAST_NAME => 'ERROR',
  }

  error_triggers = {
    described_class::TIMEOUT_LAST_NAME => 'timeout',
    described_class::SERVER_ERROR_LAST_NAME => 'server_error',
    described_class::RATE_LIMITED_LAST_NAME => 'rate_limited',
    described_class::CONNECTION_FAILED_LAST_NAME => 'connection_failed',
  }

  it_behaves_like 'a veteran status confirmation client'

  it 'uses the documented trigger last names' do
    expect(described_class::CONFIRMED_LAST_NAME).to eq('VaMockConfirmed')
    expect(not_confirmed_triggers.keys).to eq(
      %w[VaMockPersonNotFound VaMockNotTitleThirtyEight VaMockMoreResearch VaMockNotConfirmedError],
    )
    expect(error_triggers.keys).to eq(
      %w[VaMockTimeout VaMockServerError VaMockRateLimited VaMockConnectionFailed],
    )
    expect(described_class::UNEXPECTED_RESPONSE_LAST_NAME).to eq('VaMockUnexpectedResponse')
  end

  describe 'default' do
    it 'is not confirmed with PERSON_NOT_FOUND' do
      result = confirm

      expect(result).to be_a(VeteranStatus::ConfirmationResult)
      expect(result.status).to eq(:not_confirmed)
      expect(result.reason).to eq('PERSON_NOT_FOUND')
      expect(result.source).to eq(VeteranStatus::ConfirmationResult::SOURCE)
      expect(result.checked_at).to eq(checked_at)
      expect(result.fields).to eq(is_veteran: nil)
    end

    it 'does not match a substring of a trigger' do
      result = confirm(last_name: 'VaMockConfirmedSmith')

      expect(result.status).to eq(:not_confirmed)
      expect(result.reason).to eq('PERSON_NOT_FOUND')
    end

    it 'treats a nil last name as the default' do
      expect(confirm(last_name: nil).reason).to eq('PERSON_NOT_FOUND')
    end
  end

  describe 'confirmed' do
    it 'is confirmed' do
      result = confirm(last_name: 'VaMockConfirmed')

      expect(result.status).to eq(:confirmed)
      expect(result.reason).to be_nil
      expect(result.checked_at).to eq(checked_at)
      expect(result.fields).to eq(is_veteran: true)
    end

    it 'ignores case and surrounding whitespace' do
      expect(confirm(last_name: '  vamockconfirmed ').status).to eq(:confirmed)
      expect(confirm(last_name: "\tVAMOCKCONFIRMED\n").status).to eq(:confirmed)
    end
  end

  describe 'not confirmed triggers' do
    it 'covers every not-confirmed reason' do
      expect(not_confirmed_triggers.values)
        .to match_array(VeteranStatus::ConfirmationResult::NOT_CONFIRMED_REASONS)
    end

    not_confirmed_triggers.each do |trigger, reason|
      it "returns #{reason} for #{trigger}" do
        result = confirm(last_name: trigger)

        expect(result.status).to eq(:not_confirmed)
        expect(result.reason).to eq(reason)
        expect(result.checked_at).to eq(checked_at)
        expect(result.fields).to eq(is_veteran: nil)
      end
    end
  end

  describe 'fixture parity' do
    fixture_parity = {
      'VaMockConfirmed' => 'confirmed',
      'VaMockPersonNotFound' => 'not_confirmed_person_not_found',
      'VaMockNotTitleThirtyEight' => 'not_confirmed_not_title_38',
      'VaMockMoreResearch' => 'not_confirmed_more_research_required',
      'VaMockNotConfirmedError' => 'not_confirmed_error',
    }

    fixture_parity.each do |trigger, fixture_name|
      it "matches #{fixture_name}.json for #{trigger}" do
        expect(confirm(last_name: trigger)).to eq(fixture_result(fixture_name))
      end
    end

    it 'has a trigger for every not_confirmed fixture' do
      fixtures = Dir[
        Rails.root.join(
          'spec', 'fixtures', 'va_lighthouse', 'veteran_confirmation',
          'not_confirmed_*.json'
        ),
      ].map { |path| File.basename(path, '.json') }

      expect(fixtures).to match_array(fixture_parity.values.grep(/\Anot_confirmed_/))
    end
  end

  describe 'error triggers' do
    error_triggers.each do |trigger, reason|
      it "returns #{reason} for #{trigger}" do
        result = confirm(last_name: trigger)

        expect(result.status).to eq(:error)
        expect(result.reason).to eq(reason)
        expect(result.checked_at).to eq(checked_at)
        expect(result.fields).to eq(is_veteran: nil)
        expect(VeteranStatus::LighthouseConfirmationClient::ERROR_REASONS).to include(reason)
      end
    end

    it 'returns an unexpected response for VaMockUnexpectedResponse' do
      result = confirm(last_name: 'VaMockUnexpectedResponse')

      expect(result.status).to eq(:error)
      expect(result.reason).to eq(VeteranStatus::ConfirmationResult::UNEXPECTED_RESPONSE_REASON)
      expect(result.checked_at).to eq(checked_at)
    end
  end

  describe 'inputs' do
    it 'works without a middle name' do
      result = client.confirm(**person.except(:middle_name), last_name: 'VaMockConfirmed')

      expect(result.status).to eq(:confirmed)
    end

    it 'accepts a String birth date' do
      expect(confirm(last_name: 'VaMockConfirmed', birth_date: '1901-02-03').status)
        .to eq(:confirmed)
    end

    it 'accepts a Date birth date' do
      expect(confirm(last_name: 'VaMockConfirmed', birth_date: Date.new(1901, 2, 3)).status)
        .to eq(:confirmed)
    end
  end

  describe 'side effects' do
    let(:log_output) { StringIO.new }

    before do
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log_output))
      stub_request(:any, /.*/).to_raise('no request should be made')
    end

    (['Fakelastname', 'VaMockConfirmed', 'VaMockUnexpectedResponse'] +
      not_confirmed_triggers.keys + error_triggers.keys).each do |trigger|
      it "makes no request, logs nothing and leaks no input for #{trigger}" do
        result = nil
        expect { result = confirm(last_name: trigger) }.not_to raise_error

        expect(a_request(:any, /.*/)).not_to have_been_made
        expect(log_output.string).to be_empty
        [first_name, middle_name, trigger, birth_date, street, city, zip_code].each do |value|
          expect(result.to_h.to_s).not_to include(value)
        end
      end
    end

    # Deliberately strict privacy guard: the mock must not retain any input. Update this only
    # if a new instance variable is clearly not derived from the person being checked.
    it 'keeps no input in instance variables' do
      confirm(last_name: 'VaMockConfirmed')

      expect(client.instance_variables).to eq([:@clock])
    end
  end

  describe 'default clock' do
    it 'uses Time.zone.now' do
      freeze_time do
        expect(described_class.new.confirm(**person).checked_at).to eq(Time.zone.now)
      end
    end
  end
end
