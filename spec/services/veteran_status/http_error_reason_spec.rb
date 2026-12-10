require 'rails_helper'

RSpec.describe VeteranStatus::HttpErrorReason do
  def reason_for(err)
    described_class.for(err)
  end

  def response(status)
    { status:, headers: {}, body: 'secret body with PII', request: {} }
  end

  it 'maps timeouts' do
    expect(reason_for(Faraday::TimeoutError.new)).to eq('timeout')
    expect(reason_for(Faraday::ConnectionFailed.new(Net::OpenTimeout.new))).to eq('timeout')
  end

  it 'maps connection and SSL failures' do
    expect(reason_for(Faraday::ConnectionFailed.new('refused'))).to eq('connection_failed')
    expect(reason_for(Faraday::SSLError.new('bad cert'))).to eq('connection_failed')
  end

  it 'maps known HTTP statuses' do
    {
      400 => 'bad_request',
      401 => 'unauthorized',
      403 => 'forbidden',
      404 => 'not_found',
      429 => 'rate_limited',
      418 => 'client_error',
      500 => 'server_error',
      503 => 'server_error',
    }.each do |status, reason|
      error = Faraday::Error.new('boom', response(status))
      expect(reason_for(error)).to eq(reason), "status #{status}"
    end
  end

  it 'maps parsing errors to invalid_json, or to the HTTP status reason for error statuses' do
    ok = Faraday::ParsingError.new(JSON::ParserError.new('bad'), Faraday::Response.new(status: 200))
    bad = Faraday::ParsingError.new(
      JSON::ParserError.new('bad'),
      Faraday::Response.new(status: 502),
    )

    expect(reason_for(ok)).to eq('invalid_json')
    expect(reason_for(bad)).to eq('server_error')
  end

  it 'maps a nil status error to server_error' do
    expect(reason_for(Faraday::NilStatusError.new(nil))).to eq('server_error')
  end

  it 'maps anything else to unexpected_error' do
    expect(reason_for(Faraday::Error.new('boom'))).to eq('unexpected_error')
  end

  it 'only returns listed reasons' do
    expect(described_class::REASONS).to contain_exactly(
      'timeout', 'connection_failed', 'bad_request', 'unauthorized', 'forbidden', 'not_found',
      'rate_limited', 'client_error', 'server_error', 'invalid_json', 'unexpected_error'
    )
  end
end
