# frozen_string_literal: true

module VeteranStatus
  # The normalized outcome of a VA Lighthouse Service History request. Only the fields
  # confirmed for Issue #521 are kept, each under the rule in its parse method below. Values
  # are kept as VA returns them: no markers such as "honorable" or "years of service" are
  # derived here. Names and every other field are dropped, and the raw response is never
  # retained.
  #
  # A field that fails its rule becomes nil and the rest of the record is kept. The caps and
  # field limits bound #to_payload's JSON to MAX_PAYLOAD_BYTES, so it can be padded to one
  # fixed size when stored and its length reveals nothing.
  class ServiceHistoryResult
    SOURCE = 'va_lighthouse_service_history'
    STATUSES = %i[found not_found error].freeze
    UNEXPECTED_RESPONSE_REASON = 'unexpected_response'
    ERROR_REASONS = [
      *HttpErrorReason::REASONS,
      'not_configured',
      'missing_token',
      UNEXPECTED_RESPONSE_REASON,
    ].uniq.freeze

    # VA's documented discharge_status values.
    DISCHARGE_STATUSES = %w[
      honorable
      general
      bad-conduct
      other-than-honorable
      dishonorable
      honorable-absence-of-negative-report
      honorable-for-va-purposes
      dishonorable-for-va-purposes
      uncharacterized
      unknown
    ].freeze
    UNRECOGNIZED_DISCHARGE_STATUS = 'unrecognized'

    # VA's pay plan (CC, MC, ME, MO or MW with the leading M or C stripped) and grade 01-10.
    PAY_GRADE_PATTERN = /\A[CEOW](?:0[1-9]|10)\z/
    # VA branch names are short English words (Army, Air Force, National Guard, ...).
    BRANCH_PATTERN = %r{\A[A-Za-z][A-Za-z .&'/-]{0,31}\z}
    DATE_PATTERN = /\A\d{4}-\d{2}-\d{2}\z/
    DATE_RANGE = (Date.new(1900, 1, 1)..Date.new(2100, 12, 31))
    # VA declares the day totals as int32.
    MAX_DAY_COUNT = (2 ** 31) - 1

    # Bound the stored payload's size.
    MAX_EPISODES = 10
    MAX_DEPLOYMENTS = 10
    MAX_PAYLOAD_BYTES = 8192

    SUMMARY_FIELDS = {
      regular_active_duty_days: 'total_number_of_regular_active_duty_days',
      reserve_active_duty_days: 'total_number_of_reserve_active_duty_days',
      guard_active_duty_days: 'total_number_of_guard_active_duty_days',
      training_days: 'total_number_of_training_days',
    }.freeze

    Deployment = Data.define(:start_date, :end_date) do
      def to_payload
        { 'start_date' => start_date&.iso8601, 'end_date' => end_date&.iso8601 }
      end
    end

    Episode = Data.define(
      :branch_of_service,
      :pay_grade,
      :start_date,
      :end_date,
      :discharge_status,
      :deployments,
    ) do
      def to_payload
        {
          'branch_of_service' => branch_of_service,
          'pay_grade' => pay_grade,
          'start_date' => start_date&.iso8601,
          'end_date' => end_date&.iso8601,
          'discharge_status' => discharge_status,
          'deployments' => deployments.map(&:to_payload),
        }
      end
    end

    MilitarySummary = Data.define(*SUMMARY_FIELDS.keys) do
      def to_payload
        to_h.transform_keys(&:to_s)
      end
    end

    attr_reader :status, :episodes, :military_summary, :error_reason, :checked_at

    # @param [Object] body the parsed JSON body of a 200 response
    # @param [ActiveSupport::TimeWithZone] checked_at
    # @return [ServiceHistoryResult] found, or an unexpected_response error
    def self.from_response_body(body, checked_at:)
      unless body.is_a?(Hash) && body['data'].is_a?(Array)
        return error(reason: UNEXPECTED_RESPONSE_REASON, checked_at:)
      end

      new(
        status: :found,
        episodes: parse_episodes(body['data']),
        military_summary: parse_military_summary(body),
        error_reason: nil,
        checked_at:,
      )
    end

    # Rehydrates a canonical normalized payload, not a raw VA response. Reuses the field
    # rules and rejects any changed, missing or extra field rather than silently repairing
    # persisted data. Error outcomes are never storable.
    #
    # @raise [ArgumentError] if the payload is not a canonical found or not_found result
    def self.from_payload(payload, status:, checked_at:)
      if status == 'not_found' && payload == { 'episodes' => [], 'military_summary' => nil }
        return not_found(checked_at:)
      end

      unless status == 'found' && payload.is_a?(Hash) && payload['episodes'].is_a?(Array) &&
             payload['episodes'].all? { |episode| episode.is_a?(Hash) } &&
             (payload['military_summary'].nil? || payload['military_summary'].is_a?(Hash))
        raise ArgumentError, 'invalid service history payload'
      end

      body = { 'data' => payload['episodes'].map { |episode| { 'attributes' => episode } } }
      if payload['military_summary']
        body['military_summary'] = SUMMARY_FIELDS.to_h do |field, va_field|
          [va_field, payload['military_summary'][field.to_s]]
        end
      end
      result = from_response_body(body, checked_at:)
      raise ArgumentError, 'invalid service history payload' unless result.to_payload == payload

      result
    end

    # VA could not identify the veteran.
    def self.not_found(checked_at:)
      new(status: :not_found, episodes: [], military_summary: nil, error_reason: nil, checked_at:)
    end

    # @param [String] reason one of ERROR_REASONS
    def self.error(reason:, checked_at:)
      raise ArgumentError, "unknown reason: #{reason}" unless ERROR_REASONS.include?(reason)

      new(status: :error, episodes: [], military_summary: nil, error_reason: reason, checked_at:)
    end

    def initialize(status:, episodes:, military_summary:, error_reason:, checked_at:)
      @status = status
      @episodes = episodes.freeze
      @military_summary = military_summary
      @error_reason = error_reason
      @checked_at = checked_at
    end
    private_class_method :new

    def source
      SOURCE
    end

    def found?
      status == :found
    end

    # @return [Hash] the JSON-friendly payload of kept fields, for storage. Its JSON is at
    #   most MAX_PAYLOAD_BYTES.
    def to_payload
      {
        'episodes' => episodes.map(&:to_payload),
        'military_summary' => military_summary&.to_payload,
      }
    end

    class << self
      private

      def parse_episodes(data)
        episodes = data.filter_map do |item|
          attributes = item['attributes'] if item.is_a?(Hash)
          parse_episode(attributes) if attributes.is_a?(Hash)
        end

        sort_by_start_date(episodes).first(MAX_EPISODES).freeze
      end

      # Stable sort by start date, undated last.
      def sort_by_start_date(items)
        items.each_with_index
          .sort_by { |item, index| [start_date_sort_key(item), index] }
          .map(&:first)
      end

      def start_date_sort_key(item)
        item.start_date ? [0, item.start_date] : [1, DATE_RANGE.first]
      end

      def parse_episode(attributes)
        Episode.new(
          branch_of_service: parse_branch(attributes['branch_of_service']),
          pay_grade: parse_pay_grade(attributes['pay_grade']),
          start_date: parse_date(attributes['start_date']),
          end_date: parse_date(attributes['end_date']),
          discharge_status: parse_discharge_status(attributes['discharge_status']),
          deployments: parse_deployments(attributes['deployments']),
        )
      end

      def parse_deployments(deployments)
        return [] unless deployments.is_a?(Array)

        parsed = deployments.filter_map do |deployment|
          next unless deployment.is_a?(Hash)

          Deployment.new(
            start_date: parse_date(deployment['start_date']),
            end_date: parse_date(deployment['end_date']),
          )
        end
        sort_by_start_date(parsed).first(MAX_DEPLOYMENTS).freeze
      end

      # Prefers the schema's military_summary over the example's militarySummary.
      def parse_military_summary(body)
        summary = [body['military_summary'], body['militarySummary']].find { |s| s.is_a?(Hash) }
        return nil unless summary

        MilitarySummary.new(
          **SUMMARY_FIELDS.transform_values { |key| parse_day_count(summary[key]) },
        )
      end

      def parse_branch(value)
        return nil unless value.is_a?(String)

        branch = value.strip
        branch if branch.match?(BRANCH_PATTERN)
      end

      def parse_pay_grade(value)
        value if value.is_a?(String) && value.match?(PAY_GRADE_PATTERN)
      end

      def parse_date(value)
        return nil unless value.is_a?(String) && value.match?(DATE_PATTERN)

        date = Date.iso8601(value)
        date if DATE_RANGE.cover?(date)
      rescue Date::Error
        nil
      end

      def parse_discharge_status(value)
        return nil unless value.is_a?(String) && value.present?

        DISCHARGE_STATUSES.include?(value) ? value : UNRECOGNIZED_DISCHARGE_STATUS
      end

      def parse_day_count(value)
        value if value.is_a?(Integer) && value.between?(0, MAX_DAY_COUNT)
      end
    end
  end
end
