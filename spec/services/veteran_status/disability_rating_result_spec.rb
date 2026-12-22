require 'rails_helper'

RSpec.describe VeteranStatus::DisabilityRatingResult do
  let(:checked_at) { Time.zone.parse('2026-12-21T12:00:00Z') }

  def fixture(name)
    JSON.parse(
      File.read(
        Rails.root.join('spec', 'fixtures', 'va_lighthouse', 'disability_rating', "#{name}.json"),
      ),
    )
  end

  def body_with_rating(rating)
    fixture('found').tap do |body|
      body['data']['attributes']['combined_disability_rating'] = rating
    end
  end

  describe '.from_response_body' do
    it 'keeps only the combined rating from the VA example response' do
      result = described_class.from_response_body(fixture('found'), checked_at:)

      expect(result).to be_found
      expect(result.combined_rating).to eq(100)
      expect(result.source).to eq('va_lighthouse_disability_rating_summary')
      expect(result.checked_at).to eq(checked_at)
      expect(result.error_reason).to be_nil
      expect(result.to_payload).to eq('combined_rating' => 100)
    end

    it 'is found with no rating when VA returns every indicator as null' do
      result = described_class.from_response_body(fixture('no_rating'), checked_at:)

      expect(result).to be_found
      expect(result.combined_rating).to be_nil
      expect(result.to_payload).to eq('combined_rating' => nil)
    end

    it 'accepts every combined rating VA can assign' do
      (0..100).step(10).each do |rating|
        result = described_class.from_response_body(body_with_rating(rating), checked_at:)
        expect(result.combined_rating).to eq(rating)
      end
    end

    # A value VA would never send is an error, never "no rating on record".
    [5, 45, -10, 110, 70.0, '70', true, [70], { 'value' => 70 }].each do |rating|
      it "rejects #{rating.inspect} as an unexpected response" do
        result = described_class.from_response_body(body_with_rating(rating), checked_at:)

        expect(result.status).to eq(:error)
        expect(result.error_reason).to eq('unexpected_response')
      end
    end

    [
      nil, [], 'text', {}, { 'data' => [] }, { 'data' => {} },
      { 'data' => { 'attributes' => nil } }, { 'data' => { 'attributes' => [] } },
      { 'data' => { 'attributes' => {} } },
      { 'data' => { 'attributes' => { 'combined_effective_date' => nil } } }
    ].each do |body|
      it "rejects the off-shape body #{body.inspect}" do
        expect(described_class.from_response_body(body, checked_at:).error_reason)
          .to eq('unexpected_response')
      end
    end
  end

  describe '.from_payload' do
    it 'round-trips found and no-rating payloads' do
      [100, nil].each do |rating|
        original = described_class.from_response_body(body_with_rating(rating), checked_at:)
        result = described_class.from_payload(original.to_payload, status: 'found', checked_at:)

        expect(result).to be_found
        expect(result.combined_rating).to eq(rating)
        expect(result.checked_at).to eq(checked_at)
      end
    end

    it 'round-trips not_found' do
      result = described_class.from_payload(
        { 'combined_rating' => nil }, status: 'not_found', checked_at:
      )

      expect(result.status).to eq(:not_found)
    end

    [
      [{ 'combined_rating' => 45 }, 'found'],
      [{ 'combined_rating' => '70' }, 'found'],
      [{ 'combined_rating' => 70, 'individual_ratings' => [] }, 'found'],
      [{}, 'found'],
      [[], 'found'],
      [{ 'combined_rating' => 70 }, 'not_found'],
      [{ 'combined_rating' => nil }, 'error'],
    ].each do |payload, status|
      it "rejects #{status} #{payload.inspect} rather than repairing it" do
        expect { described_class.from_payload(payload, status:, checked_at:) }
          .to raise_error(ArgumentError)
      end
    end
  end

  describe '.not_found and .error' do
    it 'builds a not-found result with no rating' do
      result = described_class.not_found(checked_at:)

      expect(result.status).to eq(:not_found)
      expect(result).not_to be_found
      expect(result.combined_rating).to be_nil
    end

    it 'accepts only listed error reasons' do
      expect(described_class.error(reason: 'timeout', checked_at:).error_reason).to eq('timeout')
      expect { described_class.error(reason: 'made up', checked_at:) }
        .to raise_error(ArgumentError)
    end

    it 'lists HTTP, configuration and parse reasons' do
      expect(described_class::ERROR_REASONS).to include(
        *VeteranStatus::HttpErrorReason::REASONS, 'not_configured', 'missing_token',
        'unexpected_response'
      )
    end
  end

  it 'does not expose the rating through inspect' do
    result = described_class.from_response_body(body_with_rating(70), checked_at:)

    expect(result.inspect).not_to include('70')
    expect(result.to_s).not_to include('70')
  end
end
