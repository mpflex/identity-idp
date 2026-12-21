# The including spec must define `client` and `authorization_request`, and stub any request the
# client makes.
RSpec.shared_examples 'a VA OAuth client' do
  # Compares against the Lighthouse client, so it is a real check only for other clients (such as
  # the mock); in the Lighthouse client's own spec it trivially passes.
  %i[configured? authorization_url exchange_code revoke].each do |method|
    it "has the same ##{method} parameters as the Lighthouse client" do
      expect(described_class.instance_method(method).parameters)
        .to eq(VeteranStatus::LighthouseOauthClient.instance_method(method).parameters)
    end
  end

  it 'returns a String authorization URL' do
    expect(client.authorization_url(authorization_request)).to be_a(String)
  end

  it 'returns a token result from #exchange_code' do
    expect(client.exchange_code(code: 'any-code', authorization_request:))
      .to be_a(VeteranStatus::OauthTokenResult)
  end

  it 'returns bad_request from #exchange_code without an authorization request' do
    expect(client.exchange_code(code: 'any-code', authorization_request: nil).error_reason)
      .to eq('bad_request')
  end

  it 'returns a boolean from #revoke' do
    expect(client.revoke(access_token: 'any-token')).to be(true).or be(false)
    expect(client.revoke(access_token: '')).to eq(false)
  end
end

# The including spec must define `client`, and stub any request the client makes.
RSpec.shared_examples 'a VA service history client' do
  it 'has the same #fetch parameters as the Lighthouse client' do
    expect(described_class.instance_method(:fetch).parameters)
      .to eq(VeteranStatus::LighthouseVerificationClient.instance_method(:fetch).parameters)
  end

  it 'accepts an injected clock' do
    expect(described_class.instance_method(:initialize).parameters).to include([:key, :clock])
  end

  it 'returns a service history result' do
    expect(client.fetch(access_token: 'any-token')).to be_a(VeteranStatus::ServiceHistoryResult)
  end
end

# The including spec must define `client`, and stub any request the client makes.
RSpec.shared_examples 'a VA disability rating client' do
  it 'has the same #disability_rating parameters as the Lighthouse client' do
    expect(described_class.instance_method(:disability_rating).parameters)
      .to eq(
        VeteranStatus::LighthouseVerificationClient.instance_method(:disability_rating).parameters,
      )
  end

  it 'returns a disability rating result' do
    expect(client.disability_rating(access_token: 'any-token'))
      .to be_a(VeteranStatus::DisabilityRatingResult)
  end
end
