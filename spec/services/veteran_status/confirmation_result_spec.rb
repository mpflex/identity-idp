require 'rails_helper'

RSpec.describe VeteranStatus::ConfirmationResult do
  let(:checked_at) { Time.zone.parse('2026-12-01T12:00:00Z') }

  def fixture(name)
    JSON.parse(
      File.read(
        Rails.root.join(
          'spec', 'fixtures', 'va_lighthouse', 'veteran_confirmation',
          "#{name}.json"
        ),
      ),
    )
  end

  describe '.from_response_body' do
    subject(:result) { described_class.from_response_body(body, checked_at:) }

    context 'when VA confirms veteran status' do
      let(:body) { fixture('confirmed') }

      it 'is confirmed with no reason' do
        expect(result.status).to eq(:confirmed)
        expect(result.reason).to be_nil
        expect(result.source).to eq(described_class::SOURCE)
        expect(result.checked_at).to eq(checked_at)
      end

      it 'marks the user as a veteran' do
        expect(result.confirmed?).to eq(true)
        expect(result.fields).to eq(is_veteran: true)
      end
    end

    {
      'not_confirmed_person_not_found' => 'PERSON_NOT_FOUND',
      'not_confirmed_not_title_38' => 'NOT_TITLE_38',
      'not_confirmed_more_research_required' => 'MORE_RESEARCH_REQUIRED',
      'not_confirmed_error' => 'ERROR',
    }.each do |fixture_name, reason|
      context "when VA does not confirm with #{reason}" do
        let(:body) { fixture(fixture_name) }

        it 'is not confirmed and keeps the reason' do
          expect(result.status).to eq(:not_confirmed)
          expect(result.reason).to eq(reason)
        end

        it 'does not assert that the user is not a veteran' do
          expect(result.confirmed?).to eq(false)
          expect(result.fields).to eq(is_veteran: nil)
        end
      end
    end

    context 'when the status uses an underscore, as the API description does' do
      let(:body) do
        { 'veteran_status' => 'not_confirmed', 'not_confirmed_reason' => 'NOT_TITLE_38' }
      end

      it 'is not confirmed' do
        expect(result.status).to eq(:not_confirmed)
        expect(result.reason).to eq('NOT_TITLE_38')
      end
    end

    context 'when a not-confirmed response has an unrecognized reason' do
      let(:body) do
        { 'veteran_status' => 'not confirmed', 'not_confirmed_reason' => 'SOMETHING_NEW' }
      end

      it 'is not confirmed with an unrecognized reason' do
        expect(result.status).to eq(:not_confirmed)
        expect(result.reason).to eq(described_class::UNRECOGNIZED_REASON)
      end
    end

    context 'when a not-confirmed response has no reason' do
      let(:body) { { 'veteran_status' => 'not confirmed' } }

      it 'is not confirmed with an unrecognized reason' do
        expect(result.status).to eq(:not_confirmed)
        expect(result.reason).to eq(described_class::UNRECOGNIZED_REASON)
      end
    end

    [
      { 'veteran_status' => 'maybe' },
      {},
      nil,
      'confirmed',
      [],
    ].each do |unexpected_body|
      context "when the body is #{unexpected_body.inspect}" do
        let(:body) { unexpected_body }

        it 'is an error with an unexpected-response reason' do
          expect(result.status).to eq(:error)
          expect(result.reason).to eq(described_class::UNEXPECTED_RESPONSE_REASON)
          expect(result.fields).to eq(is_veteran: nil)
        end
      end
    end
  end

  describe '.error' do
    subject(:result) { described_class.error(reason: 'timeout', checked_at:) }

    it 'is an error with the given reason' do
      expect(result.status).to eq(:error)
      expect(result.reason).to eq('timeout')
      expect(result.source).to eq(described_class::SOURCE)
      expect(result.checked_at).to eq(checked_at)
      expect(result.fields).to eq(is_veteran: nil)
    end
  end

  it 'does not keep the raw response' do
    expect(described_class.members).to contain_exactly(:status, :reason, :source, :checked_at)
  end
end
