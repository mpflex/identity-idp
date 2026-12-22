require 'rails_helper'

RSpec.describe VeteranStatus::Mock::VerificationMockClient do
  let(:checked_at) { Time.zone.parse('2026-12-10T12:00:00Z') }
  let(:client) { described_class.new(clock: -> { checked_at }) }
  let(:scenarios) { VeteranStatus::Mock::VaScenarios }

  before { stub_request(:any, /.*/).to_raise('the mock must not make requests') }

  it_behaves_like 'a VA service history client'

  def fetch(scenario)
    client.fetch(access_token: scenarios.token_for(scenario))
  end

  it 'returns a synthetic service history for the found scenario' do
    result = fetch('found')

    expect(result).to be_found
    expect(result.checked_at).to eq(checked_at)
    expect(result.episodes.size).to eq(2)
    expect(result.episodes.map(&:branch_of_service)).to eq(['Army', 'Air Force'])
    expect(result.military_summary.regular_active_duty_days).to be_positive
  end

  it 'passes the synthetic response through the real marker rules' do
    expect(fetch('found').to_payload)
      .to eq(
        VeteranStatus::ServiceHistoryResult.from_response_body(
          described_class::FOUND_BODY,
          checked_at:,
        ).to_payload,
      )
  end

  it 'returns found with no episodes for the no_service_history scenario' do
    result = fetch('no_service_history')

    expect(result).to be_found
    expect(result.episodes).to eq([])
  end

  it 'returns not_found for the not_identifiable scenario' do
    expect(fetch('not_identifiable').status).to eq(:not_found)
  end

  it 'returns a server_error for the service_history_error scenario' do
    result = fetch('service_history_error')

    expect(result.status).to eq(:error)
    expect(result.error_reason).to eq('server_error')
  end

  it 'returns unauthorized for a token the mock did not issue' do
    expect(client.fetch(access_token: 'real-looking-token').error_reason).to eq('unauthorized')
  end

  it 'returns not_configured when test routes are disabled, even for a mock token' do
    allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false)

    expect(fetch('found').error_reason).to eq('not_configured')
  end

  describe '#status' do
    %w[found no_service_history service_history_error no_disability_rating
       disability_rating_error].each do |scenario|
      it "confirms status independently of history and rating for #{scenario}" do
        result = client.status(access_token: scenarios.token_for(scenario))

        expect(result).to be_confirmed
        expect(result.source).to eq(VeteranStatus::LighthouseVerificationClient::STATUS_SOURCE)
        expect(result.checked_at).to eq(checked_at)
      end
    end

    {
      'not_identifiable' => 'PERSON_NOT_FOUND',
      'not_title_38' => 'NOT_TITLE_38',
      'more_research_required' => 'MORE_RESEARCH_REQUIRED',
      'not_confirmed_error' => 'ERROR',
    }.each do |scenario, reason|
      it "returns the #{reason} not-confirmed outcome" do
        result = client.status(access_token: scenarios.token_for(scenario))

        expect(result.status).to eq(:not_confirmed)
        expect(result.reason).to eq(reason)
        expect(result.fields).to eq(is_veteran: nil)
      end
    end

    it 'can fail status while returning history' do
      token = scenarios.token_for('status_error')

      expect(client.status(access_token: token).reason).to eq('server_error')
      expect(client.service_history(access_token: token)).to be_found
    end

    it 'rejects unknown or absent tokens and works only with test routes' do
      expect(client.status(access_token: 'unknown').reason).to eq('unauthorized')
      expect(client.status(access_token: '').reason).to eq('missing_token')
      allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false)
      expect(client.status(access_token: scenarios.token_for('found')).reason)
        .to eq('not_configured')
    end
  end

  describe '#disability_rating' do
    it_behaves_like 'a VA disability rating client'

    def disability_rating(scenario)
      client.disability_rating(access_token: scenarios.token_for(scenario))
    end

    %w[found no_service_history service_history_error status_error].each do |scenario|
      it "returns the synthetic combined rating for #{scenario}" do
        result = disability_rating(scenario)

        expect(result).to be_found
        expect(result.combined_rating).to eq(70)
        expect(result.checked_at).to eq(checked_at)
      end
    end

    it 'passes the synthetic response through the real rules' do
      expect(disability_rating('found').to_payload).to eq(
        VeteranStatus::DisabilityRatingResult.from_response_body(
          described_class::DISABILITY_RATING_BODY, checked_at:
        ).to_payload,
      )
    end

    it 'returns a successful summary with no combined rating on record' do
      result = disability_rating('no_disability_rating')

      expect(result).to be_found
      expect(result.combined_rating).to be_nil
      expect(result.checked_at).to eq(checked_at)
      expect(result.to_payload).to eq(
        VeteranStatus::DisabilityRatingResult.from_response_body(
          described_class::NO_DISABILITY_RATING_BODY, checked_at:
        ).to_payload,
      )
      expect(fetch('no_disability_rating')).to be_found
    end

    it 'fails the rating independently of status and service history' do
      result = disability_rating('disability_rating_error')

      expect(result.status).to eq(:error)
      expect(result.error_reason).to eq('server_error')
      expect(result.checked_at).to eq(checked_at)
      expect(fetch('disability_rating_error')).to be_found
    end

    it 'returns not_found for the not_identifiable scenario' do
      expect(disability_rating('not_identifiable').status).to eq(:not_found)
    end

    it 'rejects unknown or absent tokens and works only with test routes' do
      expect(client.disability_rating(access_token: 'unknown').error_reason).to eq('unauthorized')
      expect(client.disability_rating(access_token: '').error_reason).to eq('missing_token')
      allow(IdentityConfig.store).to receive(:enable_test_routes).and_return(false)
      expect(disability_rating('found').error_reason).to eq('not_configured')
    end
  end

  it 'returns missing_token for a blank token' do
    expect(client.fetch(access_token: '').error_reason).to eq('missing_token')
    expect(client.fetch(access_token: nil).error_reason).to eq('missing_token')
  end
end
