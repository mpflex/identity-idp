# frozen_string_literal: true

module VeteranStatus
  # Maps a verified user's PII to the keyword arguments of
  # VeteranStatus::LighthouseConfirmationClient#confirm.
  #
  # Names pass through unchanged apart from trimming surrounding whitespace (no
  # transliteration). Blank or invalid required fields are left out of params and listed in
  # missing_fields so callers can skip the VA call.
  module ConfirmationParams
    # VA expects the ISO alpha-3 code (unconfirmed vs 'US'). This is the only place it is defined.
    COUNTRY = 'USA'
    REQUIRED_FIELDS = %i[
      first_name last_name birth_date street_address_line1 city state zip_code
    ].freeze
    ZIP_PATTERN = /\A(\d{5})(?:-?\d{4})?\z/
    ISO_DATE_PATTERN = /\A\d{4}-\d{2}-\d{2}\z/
    AMERICAN_DATE_PATTERN = /\A#{DateParser::AMERICAN_REGEX.source}\z/

    # params holds PII, so it is only reachable through its reader. Every serialization and
    # inspection method exposes only missing_fields.
    class Mapped
      attr_reader :params, :missing_fields

      # @param [Hash] params keyword arguments for the confirmation client
      # @param [Array<Symbol>] missing_fields
      def initialize(params:, missing_fields:)
        @params = params.freeze
        @missing_fields = missing_fields.freeze
        freeze
      end

      def complete?
        missing_fields.empty?
      end

      def to_h
        { missing_fields: }
      end

      def as_json(*)
        { 'missing_fields' => missing_fields.map(&:to_s) }
      end

      def to_json(*args)
        as_json.to_json(*args)
      end

      def deconstruct_keys(_keys)
        to_h
      end

      def deconstruct
        [missing_fields]
      end

      def inspect
        "#<#{self.class.name} missing_fields=#{missing_fields.inspect}>"
      end

      alias_method :to_s, :inspect

      def pretty_print(pp)
        pp.text(inspect)
      end
    end

    # @param [Pii::Attributes, nil] pii
    # @return [Mapped] never raises
    def self.from_pii(pii)
      values = {
        first_name: string(pii&.first_name),
        middle_name: string(pii&.middle_name),
        last_name: string(pii&.last_name),
        birth_date: birth_date(pii&.dob),
        street_address_line1: string(pii&.address1),
        city: string(pii&.city),
        state: string(pii&.state),
        zip_code: zip5(pii&.zipcode),
      }

      Mapped.new(
        params: values.compact.merge(country: COUNTRY),
        missing_fields: REQUIRED_FIELDS.select { |field| values[field].nil? },
      )
    end

    # Non-Strings count as missing.
    def self.string(value)
      value.to_s.strip.presence if value.is_a?(String)
    end
    private_class_method :string

    # Accepts a Date, a strict ISO YYYY-MM-DD string or an American M/D/YYYY string. Anything
    # else, including an impossible calendar date, counts as missing.
    def self.birth_date(value)
      return value if value.is_a?(Date)

      string = string(value)
      return nil if string.nil?

      if ISO_DATE_PATTERN.match?(string)
        Date.iso8601(string)
      elsif (match = AMERICAN_DATE_PATTERN.match(string))
        Date.new(match[:year].to_i, match[:month].to_i, match[:day].to_i)
      end
    rescue Date::Error
      nil
    end
    private_class_method :birth_date

    def self.zip5(value)
      string(value)&.match(ZIP_PATTERN)&.[](1)
    end
    private_class_method :zip5
  end
end
