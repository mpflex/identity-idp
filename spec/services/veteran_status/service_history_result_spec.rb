require 'rails_helper'

RSpec.describe VeteranStatus::ServiceHistoryResult do
  let(:checked_at) { Time.zone.parse('2026-12-10T12:00:00Z') }
  let(:fixture_body) do
    JSON.parse(
      File.read(
        Rails.root.join('spec', 'fixtures', 'va_lighthouse', 'service_history', 'found.json'),
      ),
    )
  end
  let(:body) { fixture_body }

  subject(:result) { described_class.from_response_body(body, checked_at:) }

  def episode_attributes(overrides = {})
    fixture_body['data'].first['attributes'].merge(overrides.stringify_keys)
  end

  def body_with_episodes(*attributes)
    fixture_body.merge(
      'data' => attributes.map do |attrs|
        { 'type' => 'service-history-episodes', 'attributes' => attrs }
      end,
    )
  end

  describe '.from_response_body with the VA example response' do
    it 'is found, with the source and time' do
      expect(result.status).to eq(:found)
      expect(result).to be_found
      expect(result.source).to eq('va_lighthouse_service_history')
      expect(result.checked_at).to eq(checked_at)
      expect(result.error_reason).to be_nil
    end

    it 'keeps the confirmed episode fields' do
      expect(result.episodes).to eq(
        [
          described_class::Episode.new(
            branch_of_service: 'Air Force',
            pay_grade: 'E07',
            start_date: Date.new(1991, 5, 29),
            end_date: Date.new(2011, 6, 30),
            discharge_status: 'honorable',
            deployments: [
              described_class::Deployment.new(
                start_date: Date.new(1948, 10, 10),
                end_date: Date.new(1949, 10, 9),
              ),
            ],
          ),
        ],
      )
    end

    it 'keeps the military summary day totals from militarySummary' do
      expect(result.military_summary).to eq(
        described_class::MilitarySummary.new(
          regular_active_duty_days: 444,
          reserve_active_duty_days: 90,
          guard_active_duty_days: 60,
          training_days: 10,
        ),
      )
    end

    it 'drops names and every field that was not confirmed' do
      serialized = [result.to_payload.to_json, result.inspect, result.to_json].join

      %w[
        Jessie Price first_name last_name service_type component_of_service separation_reason
        SUFFICIENT combat KOR location active_duty_status duty_status
      ].each do |dropped|
        expect(serialized).not_to include(dropped), dropped
      end
    end
  end

  describe 'military summary key' do
    it 'reads military_summary, the schema casing' do
      body = fixture_body.except('militarySummary')
        .merge('military_summary' => fixture_body['militarySummary'])

      expect(described_class.from_response_body(body, checked_at:).military_summary.training_days)
        .to eq(10)
    end

    it 'prefers military_summary when both are present' do
      body = fixture_body.merge(
        'military_summary' => fixture_body['militarySummary'].merge(
          'total_number_of_training_days' => 11,
        ),
      )

      expect(described_class.from_response_body(body, checked_at:).military_summary.training_days)
        .to eq(11)
    end

    it 'falls back to militarySummary when military_summary is not an object' do
      body = fixture_body.merge('military_summary' => 'nope')

      expect(described_class.from_response_body(body, checked_at:).military_summary.training_days)
        .to eq(10)
    end

    it 'is nil when absent or not an object' do
      expect(
        described_class.from_response_body(fixture_body.except('militarySummary'), checked_at:)
          .military_summary,
      ).to be_nil
      expect(
        described_class.from_response_body(
          fixture_body.merge('militarySummary' => 'nope'),
          checked_at:,
        ).military_summary,
      ).to be_nil
    end

    it 'keeps only non-negative integer totals' do
      body = fixture_body.merge(
        'militarySummary' => {
          'total_number_of_regular_active_duty_days' => -1,
          'total_number_of_reserve_active_duty_days' => '90',
          'total_number_of_guard_active_duty_days' => 1.5,
          'total_number_of_training_days' => 0,
        },
      )

      expect(described_class.from_response_body(body, checked_at:).military_summary).to eq(
        described_class::MilitarySummary.new(
          regular_active_duty_days: nil,
          reserve_active_duty_days: nil,
          guard_active_duty_days: nil,
          training_days: 0,
        ),
      )
    end

    it 'keeps totals up to the int32 maximum only' do
      body = fixture_body.merge(
        'militarySummary' => {
          'total_number_of_regular_active_duty_days' => (2 ** 31) - 1,
          'total_number_of_reserve_active_duty_days' => 2 ** 31,
          'total_number_of_guard_active_duty_days' => 10 ** 30,
        },
      )

      summary = described_class.from_response_body(body, checked_at:).military_summary

      expect(summary.regular_active_duty_days).to eq((2 ** 31) - 1)
      expect(summary.reserve_active_duty_days).to be_nil
      expect(summary.guard_active_duty_days).to be_nil
      expect(summary.training_days).to be_nil
    end
  end

  describe 'an empty list' do
    let(:body) { { 'data' => [] } }

    it 'is found with no episodes, meaning VA has no service history on record' do
      expect(result).to be_found
      expect(result.episodes).to eq([])
      expect(result.military_summary).to be_nil
    end
  end

  describe 'unexpected bodies' do
    [nil, [], 'string', {}, { 'data' => 'nope' }, { 'data' => nil }].each do |bad_body|
      it "is an error for #{bad_body.inspect}" do
        result = described_class.from_response_body(bad_body, checked_at:)

        expect(result.status).to eq(:error)
        expect(result.error_reason).to eq('unexpected_response')
        expect(result.episodes).to eq([])
      end
    end

    it 'skips episodes that are not objects or have no attributes object' do
      body = fixture_body.merge(
        'data' => ['nope', { 'attributes' => 'nope' }, {}, fixture_body['data'].first],
      )

      expect(described_class.from_response_body(body, checked_at:).episodes.size).to eq(1)
    end
  end

  describe 'field rules' do
    def episode_for(overrides)
      described_class.from_response_body(
        body_with_episodes(episode_attributes(overrides)),
        checked_at:,
      ).episodes.first
    end

    describe 'branch_of_service' do
      it 'trims whitespace' do
        expect(episode_for(branch_of_service: "  Army \n").branch_of_service).to eq('Army')
      end

      it "keeps VA's branch names" do
        ['Army', 'Air Force', 'National Guard', 'Marine Corps', 'Coast Guard', 'Space Force',
         'NOAA', 'Public Health Service'].each do |value|
          expect(episode_for(branch_of_service: value).branch_of_service).to eq(value)
        end
      end

      it 'keeps 32 characters' do
        expect(episode_for(branch_of_service: 'A' * 32).branch_of_service).to eq('A' * 32)
      end

      it 'is nil when blank, too long, not a string, or not plain ASCII words' do
        ['', '   ', 'A' * 33, 12, nil, "Ar\u0000my", 'Armée', '123 Army', 'Army <b>', 'Army@x']
          .each do |value|
            expect(episode_for(branch_of_service: value).branch_of_service)
              .to be_nil, value.inspect
          end
      end
    end

    describe 'pay_grade' do
      it 'keeps VA pay grades' do
        %w[E07 W01 O03 C10 E01].each do |value|
          expect(episode_for(pay_grade: value).pay_grade).to eq(value)
        end
      end

      it 'is nil otherwise' do
        ['', 'E7', 'E007', 'e07', 'MC01', 'ME07', 'E00', 'E11', 'X05', '07', nil, 7].each do |value|
          expect(episode_for(pay_grade: value).pay_grade).to be_nil, value.inspect
        end
      end
    end

    describe 'dates' do
      it 'is nil for invalid or non-ISO dates' do
        ['2011-02-30', '06/30/2011', '2011-6-30', '', nil, 20110630, '2011-06-30T00:00:00Z',
         '0000-01-01', '1899-12-31', '2101-01-01']
          .each do |value|
            episode = episode_for(start_date: value, end_date: value)
            expect(episode.start_date).to be_nil, value.inspect
            expect(episode.end_date).to be_nil, value.inspect
          end
      end
    end

    describe 'discharge_status' do
      it "keeps each of VA's documented codes" do
        described_class::DISCHARGE_STATUSES.each do |code|
          expect(episode_for(discharge_status: code).discharge_status).to eq(code)
        end
        expect(described_class::DISCHARGE_STATUSES.size).to eq(10)
      end

      it 'is unrecognized for any other string' do
        ['HONORABLE', 'great'].each do |value|
          expect(episode_for(discharge_status: value).discharge_status)
            .to eq('unrecognized'), value.inspect
        end
      end

      it 'is nil for null, blank or non-strings' do
        [nil, '', 3, true].each do |value|
          expect(episode_for(discharge_status: value).discharge_status).to be_nil, value.inspect
        end
      end
    end

    describe 'deployments' do
      it 'keeps only dates and drops the location' do
        episode = episode_for(
          deployments: [{ 'start_date' => '2003-03-20', 'end_date' => 'bad', 'location' => 'IRQ' }],
        )

        expect(episode.deployments).to eq(
          [described_class::Deployment.new(start_date: Date.new(2003, 3, 20), end_date: nil)],
        )
      end

      it 'is empty when missing or not a list, and skips non-objects' do
        expect(episode_for(deployments: nil).deployments).to eq([])
        expect(episode_for(deployments: 'nope').deployments).to eq([])
        expect(episode_for(deployments: ['nope', 1]).deployments).to eq([])
      end

      it 'keeps at most MAX_DEPLOYMENTS' do
        deployments = Array.new(25) { { 'start_date' => '2003-03-20', 'end_date' => '2003-09-20' } }

        expect(episode_for(deployments:).deployments.size).to eq(described_class::MAX_DEPLOYMENTS)
      end

      it 'sorts by start date, undated last, before capping' do
        repeated = Array.new(described_class::MAX_DEPLOYMENTS) do
          { 'start_date' => '2010-01-01', 'end_date' => '2010-06-01' }
        end
        deployments = [{ 'start_date' => nil, 'end_date' => '2001-01-01' }] + repeated +
                      [{ 'start_date' => '2003-03-20', 'end_date' => '2003-09-20' }]

        kept = episode_for(deployments:).deployments

        expect(kept.first.start_date).to eq(Date.new(2003, 3, 20))
        expect(kept.map(&:start_date)).not_to include(nil)
      end

      it 'is frozen' do
        expect(episode_for({}).deployments).to be_frozen
      end
    end
  end

  describe 'episode order and limits' do
    it 'sorts by start date, undated last' do
      result = described_class.from_response_body(
        body_with_episodes(
          episode_attributes(start_date: '2005-01-01', pay_grade: 'E05'),
          episode_attributes(start_date: nil, pay_grade: 'E09'),
          episode_attributes(start_date: '1991-05-29', pay_grade: 'E03'),
        ),
        checked_at:,
      )

      expect(result.episodes.map(&:pay_grade)).to eq(%w[E03 E05 E09])
    end

    it 'keeps at most MAX_EPISODES' do
      result = described_class.from_response_body(
        body_with_episodes(*Array.new(25) { episode_attributes }),
        checked_at:,
      )

      expect(result.episodes.size).to eq(described_class::MAX_EPISODES)
      expect(result.episodes).to be_frozen
    end

    it 'bounds the payload of a maximal result to MAX_PAYLOAD_BYTES' do
      deployment = { 'start_date' => '2003-03-20', 'end_date' => '2003-09-20' }
      episode = episode_attributes(
        branch_of_service: 'A' * 32,
        pay_grade: 'W10',
        discharge_status: 'honorable-absence-of-negative-report',
        deployments: Array.new(described_class::MAX_DEPLOYMENTS + 5) { deployment },
      )
      body = body_with_episodes(*Array.new(described_class::MAX_EPISODES + 5) { episode }).merge(
        'military_summary' => described_class::SUMMARY_FIELDS.values.index_with { (2 ** 31) - 1 },
      )

      payload = described_class.from_response_body(body, checked_at:).to_payload.to_json

      expect(payload.bytesize).to be <= described_class::MAX_PAYLOAD_BYTES
    end
  end

  describe '.from_payload' do
    it 'rehydrates a canonical found snapshot with dates and summary totals' do
      restored = described_class.from_payload(result.to_payload, status: 'found', checked_at:)

      expect(restored.status).to eq(:found)
      expect(restored.episodes).to eq(result.episodes)
      expect(restored.military_summary).to eq(result.military_summary)
      expect(restored.checked_at).to eq(checked_at)
    end

    it 'rehydrates empty history and not_found as distinct outcomes' do
      payload = { 'episodes' => [], 'military_summary' => nil }

      expect(described_class.from_payload(payload, status: 'found', checked_at:)).to be_found
      expect(described_class.from_payload(payload, status: 'not_found', checked_at:).status)
        .to eq(:not_found)
    end

    it 'rejects unsupported statuses and noncanonical top-level shapes' do
      ['error', nil, 1].each do |status|
        expect { described_class.from_payload(result.to_payload, status:, checked_at:) }
          .to raise_error(ArgumentError, 'invalid service history payload')
      end
      [nil, [], {}, { 'episodes' => ['not an object'] }].each do |payload|
        expect { described_class.from_payload(payload, status: 'found', checked_at:) }
          .to raise_error(ArgumentError, 'invalid service history payload')
      end
    end

    it 'rejects extra fields, invalid values and oversized lists instead of repairing them' do
      episode = result.to_payload['episodes'].first
      summary = result.to_payload['military_summary']
      [
        episode.merge('first_name' => 'synthetic'),
        episode.merge('pay_grade' => 'invalid'),
        episode.merge('start_date' => 'not a date'),
        episode.merge('deployments' => 'not a list'),
        episode.merge(
          'deployments' => [{ 'start_date' => nil, 'end_date' => nil, 'location' => 'X' }],
        ),
      ].each do |attributes|
        payload = { 'episodes' => [attributes], 'military_summary' => summary }
        expect { described_class.from_payload(payload, status: 'found', checked_at:) }
          .to raise_error(ArgumentError, 'invalid service history payload')
      end
      payload = {
        'episodes' => Array.new(described_class::MAX_EPISODES + 1) { episode },
        'military_summary' => summary,
      }
      expect { described_class.from_payload(payload, status: 'found', checked_at:) }
        .to raise_error(ArgumentError, 'invalid service history payload')
    end
  end

  describe '#to_payload' do
    it 'is a JSON-friendly payload of only the kept fields' do
      expect(result.to_payload).to eq(
        'episodes' => [
          {
            'branch_of_service' => 'Air Force',
            'pay_grade' => 'E07',
            'start_date' => '1991-05-29',
            'end_date' => '2011-06-30',
            'discharge_status' => 'honorable',
            'deployments' => [{ 'start_date' => '1948-10-10', 'end_date' => '1949-10-09' }],
          },
        ],
        'military_summary' => {
          'regular_active_duty_days' => 444,
          'reserve_active_duty_days' => 90,
          'guard_active_duty_days' => 60,
          'training_days' => 10,
        },
      )
    end

    it 'has a nil summary when there is none' do
      expect(described_class.from_response_body({ 'data' => [] }, checked_at:).to_payload)
        .to eq('episodes' => [], 'military_summary' => nil)
    end
  end

  describe '.not_found' do
    it 'means VA could not identify the veteran' do
      result = described_class.not_found(checked_at:)

      expect(result.status).to eq(:not_found)
      expect(result).not_to be_found
      expect(result.episodes).to eq([])
      expect(result.military_summary).to be_nil
      expect(result.error_reason).to be_nil
    end
  end

  describe '.error' do
    it 'carries a fixed reason' do
      result = described_class.error(reason: 'timeout', checked_at:)

      expect(result.status).to eq(:error)
      expect(result.error_reason).to eq('timeout')
      expect(result.episodes).to eq([])
    end

    it 'rejects unknown reasons' do
      expect { described_class.error(reason: 'surprise', checked_at:) }
        .to raise_error(ArgumentError)
    end

    it 'accepts every listed reason' do
      described_class::ERROR_REASONS.each do |reason|
        expect(described_class.error(reason:, checked_at:).error_reason).to eq(reason)
      end
    end
  end
end
