# The including spec must define `client` and `person`, and stub any request the client makes.
RSpec.shared_examples 'a veteran status confirmation client' do
  # Compares against the Lighthouse client, so it is a real check only for other clients (such as
  # the mock); in the Lighthouse client's own spec it trivially passes.
  it 'has the same #confirm parameters as the Lighthouse client' do
    expect(described_class.instance_method(:confirm).parameters)
      .to eq(VeteranStatus::LighthouseConfirmationClient.instance_method(:confirm).parameters)
  end

  it 'accepts an injected clock' do
    expect(described_class.instance_method(:initialize).parameters).to include([:key, :clock])
  end

  it 'returns a confirmation result' do
    expect(client.confirm(**person)).to be_a(VeteranStatus::ConfirmationResult)
  end
end
