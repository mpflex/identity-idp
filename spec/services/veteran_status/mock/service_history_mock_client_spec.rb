require 'rails_helper'

RSpec.describe VeteranStatus::Mock::ServiceHistoryMockClient do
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

  it 'returns missing_token for a blank token' do
    expect(client.fetch(access_token: '').error_reason).to eq('missing_token')
    expect(client.fetch(access_token: nil).error_reason).to eq('missing_token')
  end
end
