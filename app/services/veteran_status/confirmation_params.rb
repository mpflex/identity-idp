# frozen_string_literal: true

module VeteranStatus
  # Maps a verified user's PII to the keyword arguments of
  # VeteranStatus::LighthouseConfirmationClient#confirm.
  #
  # Each string field is transliterated to ASCII, cleaned to the characters VA accepts and then
  # checked against VA's pattern for that field (VA_PATTERNS). Cleaning removes characters, never
  # whole name parts. A required field that is blank or still invalid is left out of params and
  # listed in missing_fields, so callers skip the VA call rather than get a 400. An invalid
  # optional field (middle name, address line 2) is just left out.
  module ConfirmationParams
    # VA's spec gives 'USA' as its only country example. Whether production expects 'USA' or 'US' is
    # still to be confirmed with VA. This is the only place it is defined.
    COUNTRY = 'USA'
    REQUIRED_FIELDS = %i[
      first_name last_name birth_date street_address_line1 city state zip_code
    ].freeze
    ZIP_PATTERN = /\A(\d{5})(?:-?\d{4})?\z/
    ISO_DATE_PATTERN = /\A\d{4}-\d{2}-\d{2}\z/
    AMERICAN_DATE_PATTERN = /\A#{DateParser::AMERICAN_REGEX.source}\z/

    # VA's input patterns for each request field, from the VeteranStatusRequest schema in
    # https://api.va.gov/internal/docs/veteran-confirmation/v1/openapi.json (read 2026-12-07).
    # Anchored with \A and \z, and required to be non-empty.
    NAME_PATTERN = %r{\A[A-Za-z]+([-'/\\\s][A-Za-z]+){0,9}\z}
    ADDRESS_PATTERN = %r{\A[a-zA-Z0-9\s,'#.\-/\\]+\z}
    CITY_PATTERN = %r{\A[a-zA-Z0-9\s,'.\-/\\]+\z}
    REGION_PATTERN = /\A[a-zA-Z]+(?:[\s-][a-zA-Z]+){0,9}\z/
    VA_PATTERNS = {
      first_name: NAME_PATTERN,
      middle_name: NAME_PATTERN,
      last_name: NAME_PATTERN,
      street_address_line1: ADDRESS_PATTERN,
      street_address_line2: ADDRESS_PATTERN,
      city: CITY_PATTERN,
      state: REGION_PATTERN,
      zip_code: /\A[A-Za-z0-9 -]{1,16}\z/,
      country: REGION_PATTERN,
    }.freeze

    NAME_SEPARATORS = "-'/\\ "
    NAME_DISALLOWED = /[^A-Za-z#{Regexp.escape(NAME_SEPARATORS)}]/
    NAME_SEPARATOR_RUN = /([#{Regexp.escape(NAME_SEPARATORS)}])[#{Regexp.escape(NAME_SEPARATORS)}]+/
    NAME_EDGE_SEPARATORS =
      /\A[#{Regexp.escape(NAME_SEPARATORS)}]+|[#{Regexp.escape(NAME_SEPARATORS)}]+\z/
    ADDRESS_DISALLOWED = %r{[^a-zA-Z0-9 ,'#.\-/\\]}
    CITY_DISALLOWED = %r{[^a-zA-Z0-9 ,'.\-/\\]}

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
        first_name: va_name(pii&.first_name),
        middle_name: va_name(pii&.middle_name),
        last_name: va_name(pii&.last_name),
        birth_date: birth_date(pii&.dob),
        street_address_line1: address(pii&.address1, :street_address_line1),
        street_address_line2: address(pii&.address2, :street_address_line2),
        city: address(pii&.city, :city),
        state: matching(string(pii&.state), :state),
        zip_code: zip5(pii&.zipcode),
      }

      Mapped.new(
        params: values.compact.merge(country: COUNTRY),
        missing_fields: REQUIRED_FIELDS.select { |field| values[field].nil? },
      )
    end

    # Non-Strings count as missing. Strings are read as UTF-8 first (see utf8).
    def self.string(value)
      utf8(value).strip.presence if value.is_a?(String)
    end
    private_class_method :string

    # A binary string is read as UTF-8 bytes; a string in another encoding is converted. Invalid
    # bytes are dropped, so the rest of the value is kept. The value is also NFC-normalized, so an
    # accent typed as a combining mark transliterates like a precomposed one.
    def self.utf8(value)
      text = value.dup
      text.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
      unless text.encoding == Encoding::UTF_8
        text = text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '')
      end
      text.scrub('').unicode_normalize(:nfc)
    end
    private_class_method :utf8

    # A disallowed character becomes a space rather than being deleted, so punctuation between two
    # name parts can't join them ('St.John' becomes 'St John', not 'StJohn'). Control and
    # formatting characters, and combining marks, are deleted.
    def self.va_name(value)
      cleaned = ascii(value)
        &.gsub(NAME_DISALLOWED, ' ')
        &.gsub(NAME_SEPARATOR_RUN, '\1')
        &.gsub(NAME_EDGE_SEPARATORS, '')
      matching(cleaned, :first_name)
    end
    private_class_method :va_name

    def self.address(value, field)
      disallowed = field == :city ? CITY_DISALLOWED : ADDRESS_DISALLOWED
      cleaned = ascii(value)&.gsub(disallowed, ' ')&.squeeze(' ')&.strip
      matching(cleaned, field)
    end
    private_class_method :address

    # Transliterates to ASCII; characters with no ASCII form become '?', which cleaning turns into a
    # space. Never raises: a value that can't be transliterated counts as missing.
    def self.ascii(value)
      text = string(value)&.gsub(/[\p{Cc}\p{Cf}\p{Mn}]/, '')
      return nil if text.blank?

      UspsInPersonProofing::Transliterator.new.transliterate(text).transliterated
    rescue StandardError
      nil
    end
    private_class_method :ascii

    def self.matching(value, field)
      value if value.present? && VA_PATTERNS.fetch(field).match?(value)
    end
    private_class_method :matching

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
