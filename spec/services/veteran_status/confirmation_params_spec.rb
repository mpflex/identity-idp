require 'rails_helper'

RSpec.describe VeteranStatus::ConfirmationParams do
  let(:applicant) { Idp::Constants::MOCK_IDV_APPLICANT }
  let(:pii) { Pii::Attributes.new_from_hash(applicant) }

  def mapped_for(**overrides)
    described_class.from_pii(Pii::Attributes.new_from_hash(applicant.merge(overrides)))
  end

  # new_from_hash squishes strings, so this builds the struct directly to keep whitespace.
  def mapped_raw(**overrides)
    attrs = applicant.slice(*Pii::Attributes.members).merge(overrides)
    described_class.from_pii(Pii::Attributes.new(**attrs))
  end

  it 'defines the VA country code' do
    expect(described_class::COUNTRY).to eq('USA')
  end

  describe '.from_pii' do
    it 'maps the mock applicant to exactly the request keywords' do
      mapped = described_class.from_pii(pii)

      expect(mapped.params).to eq(
        first_name: 'FAKEY',
        last_name: 'MCFAKERSON',
        birth_date: Date.new(1938, 10, 6),
        street_address_line1: '1 FAKE RD',
        city: 'GREAT FALLS',
        state: 'MT',
        zip_code: '59010',
        country: 'USA',
      )
      expect(mapped.params[:middle_name]).to be_nil
      expect(mapped.missing_fields).to eq([])
      expect(mapped.complete?).to eq(true)
    end

    it 'includes a present middle name and drops a blank one' do
      expect(mapped_for(middle_name: 'Q').params[:middle_name]).to eq('Q')
      expect(mapped_for(middle_name: '').params).not_to have_key(:middle_name)
    end

    describe 'string fields' do
      it 'strips surrounding whitespace' do
        expect(mapped_raw(first_name: '  FAKEY  ').params[:first_name]).to eq('FAKEY')
      end

      it 'treats a whitespace-only value as missing' do
        mapped = mapped_raw(first_name: " \t ")

        expect(mapped.params).not_to have_key(:first_name)
        expect(mapped.missing_fields).to eq([:first_name])
      end

      it 'treats a non-String value as missing' do
        mapped = mapped_raw(first_name: 1)

        expect(mapped.params).not_to have_key(:first_name)
        expect(mapped.missing_fields).to eq([:first_name])
      end
    end

    describe 'zip_code' do
      it 'takes the 5-digit ZIP from a ZIP or ZIP+4' do
        %w[59010 59010-1234 590101234].each do |zipcode|
          expect(mapped_for(zipcode:).params[:zip_code]).to eq('59010')
        end
      end

      it 'treats a short, long, partial or non-numeric ZIP as missing' do
        %w[5901 abcde 590101 12345abc 59010-12].each do |zipcode|
          mapped = mapped_for(zipcode:)

          expect(mapped.params).not_to have_key(:zip_code)
          expect(mapped.missing_fields).to eq([:zip_code])
        end
      end
    end

    describe 'birth_date' do
      it 'parses an American-style date' do
        expect(mapped_for(dob: '10/06/1938').params[:birth_date]).to eq(Date.new(1938, 10, 6))
      end

      it 'parses a single-digit American-style date' do
        expect(mapped_for(dob: '1/2/1938').params[:birth_date]).to eq(Date.new(1938, 1, 2))
      end

      it 'parses a strict ISO 8601 date' do
        expect(mapped_for(dob: '1938-10-06').params[:birth_date]).to eq(Date.new(1938, 10, 6))
      end

      it 'treats an unparseable, loose, invalid, nil or empty date as missing without raising' do
        [
          'garbage', '5', 'Oct 6 1938', '1938-02-30', '19381006', '1938-10-6',
          'x10/06/1938', '10/06/1938x', '13/40/1938', nil, ''
        ].each do |dob|
          mapped = nil
          expect { mapped = mapped_for(dob:) }.not_to raise_error

          expect(mapped.params).not_to have_key(:birth_date)
          expect(mapped.missing_fields).to eq([:birth_date])
        end
      end
    end

    it 'passes every mock trigger last name through unchanged' do
      mock = VeteranStatus::Mock::ConfirmationMockClient
      triggers = mock.constants.grep(/_LAST_NAME\z/).map { |name| mock.const_get(name) }

      expect(triggers).to include(mock::CONFIRMED_LAST_NAME, mock::TIMEOUT_LAST_NAME)
      triggers.each do |last_name|
        expect(mapped_for(last_name:).params[:last_name]).to eq(last_name)
      end
    end

    describe 'names' do
      it 'transliterates diacritics to ASCII' do
        mapped = mapped_for(first_name: 'José', middle_name: 'Ñandú', last_name: 'Müller-Øster')

        expect(mapped.params).to include(
          first_name: 'Jose',
          middle_name: 'Nandu',
          last_name: 'Muller-Oster',
        )
        expect(mapped.missing_fields).to eq([])
      end

      it 'keeps names VA already accepts' do
        ["O'Brien", 'Smith-Jones', 'Mary Jo', 'Van der Berg', 'A/B', 'A\\B'].each do |last_name|
          expect(mapped_for(last_name:).params[:last_name]).to eq(last_name)
        end
      end

      it 'removes characters VA does not allow without dropping name parts' do
        {
          'St. John' => 'St John',
          'St.John' => 'St John',
          'Smith, Jr.' => 'Smith Jr',
          'Smith,Jr' => 'Smith Jr',
          'J.R.' => 'J R',
          'Smith_Jones' => 'Smith Jones',
          'Smith&Jones' => 'Smith Jones',
          'Smith III3' => 'Smith III',
          'Fakey (Q)' => 'Fakey Q',
          'Fakey(Q)' => 'Fakey Q',
          "O''Brien" => "O'Brien",
          'Smith--Jones' => 'Smith-Jones',
          'Smith - Jones' => 'Smith Jones',
          "-'Smith'-" => 'Smith',
          "O'Brien." => "O'Brien",
        }.each do |input, expected|
          expect(mapped_for(last_name: input).params[:last_name]).to eq(expected), input
        end
      end

      it 'treats a name with no Latin letters as missing' do
        ['李', 'Иван', '123', "-'."].each do |first_name|
          mapped = mapped_for(first_name:)

          expect(mapped.params).not_to have_key(:first_name)
          expect(mapped.missing_fields).to eq([:first_name])
        end
      end

      it 'treats a name with more than 10 parts as missing' do
        mapped = mapped_for(last_name: Array.new(11, 'A').join(' '))

        expect(mapped.params).not_to have_key(:last_name)
        expect(mapped.missing_fields).to eq([:last_name])
        expect(mapped_for(last_name: Array.new(10, 'A').join(' ')).missing_fields).to eq([])
      end

      it 'drops an invalid middle name without making it missing' do
        mapped = mapped_for(middle_name: '李')

        expect(mapped.params).not_to have_key(:middle_name)
        expect(mapped.missing_fields).to eq([])
        expect(mapped.complete?).to eq(true)
      end
    end

    describe 'address fields' do
      it 'transliterates and removes characters VA does not allow' do
        mapped = mapped_for(
          address1: '1 Cañón Rd & Main @ Apt #4',
          address2: 'Unit 5?',
          city: 'São Paulo #2',
        )

        expect(mapped.params).to include(
          street_address_line1: '1 Canon Rd Main Apt #4',
          street_address_line2: 'Unit 5',
          city: 'Sao Paulo 2',
        )
        expect(mapped.missing_fields).to eq([])
      end

      it 'keeps the address characters VA allows' do
        address1 = "12 O'Neil St., Apt #3-B/C\\D"

        expect(mapped_for(address1:).params[:street_address_line1]).to eq(address1)
      end

      it 'treats a required address field that is empty after cleaning as missing' do
        mapped = mapped_for(address1: '李李', city: '&&')

        expect(mapped.params).not_to include(:street_address_line1, :city)
        expect(mapped.missing_fields).to eq(%i[street_address_line1 city])
      end

      it 'maps a present address line 2 and drops a blank or invalid one' do
        expect(mapped_for(address2: 'Apt 2').params[:street_address_line2]).to eq('Apt 2')
        expect(mapped_for(address2: '').params).not_to have_key(:street_address_line2)
        expect(mapped_for(address2: '李').params).not_to have_key(:street_address_line2)
        expect(mapped_for(address2: '李').missing_fields).to eq([])
      end

      it 'treats a state VA does not accept as missing' do
        %w[M1 M- --].each do |state|
          mapped = mapped_for(state:)

          expect(mapped.params).not_to have_key(:state)
          expect(mapped.missing_fields).to eq([:state])
        end
      end
    end

    it "only ever sends values that match VA's patterns" do
      awkward = [
        'José', '李', "O''Brien", 'St. John', ' -x- ', '&', '#1', 'Æsir ß', 'a  b', '½', '☃ snow',
        "tab\tname", 'x' * 3, "'", '1/2', 'Zürich-Öst'
      ]

      awkward.each do |value|
        mapped = mapped_for(
          first_name: value,
          middle_name: value,
          last_name: value,
          address1: value,
          address2: value,
          city: value,
        )

        mapped.params.except(:birth_date).each do |field, sent|
          expect(sent).to match(described_class::VA_PATTERNS.fetch(field)),
                          "#{field} from #{value.inspect} is #{sent.inspect}"
        end
      end
    end

    describe 'string encodings' do
      it 'reads UTF-8 bytes in a binary string as UTF-8' do
        mapped = mapped_raw(last_name: 'José'.b, city: 'São Paulo'.b)

        expect(mapped.params).to include(last_name: 'Jose', city: 'Sao Paulo')
        expect(mapped.missing_fields).to eq([])
      end

      it 'drops invalid bytes and keeps the rest of the value' do
        invalid = "Jos\xFFe".dup.force_encoding(Encoding::UTF_8)
        expect(invalid.valid_encoding?).to eq(false)

        mapped = mapped_raw(
          last_name: invalid,
          address1: "1 Fake\xFF Rd".dup.force_encoding('UTF-8'),
        )

        expect(mapped.params).to include(last_name: 'Jose', street_address_line1: '1 Fake Rd')
        expect(mapped.missing_fields).to eq([])
      end

      it 'folds combining accents and deletes invisible formatting characters' do
        expect(mapped_raw(last_name: "Jose\u0301").params[:last_name]).to eq('Jose')
        expect(mapped_raw(last_name: "Ja\u200Bne").params[:last_name]).to eq('Jane')
        expect(mapped_raw(last_name: "Smith\u0000Jones").params[:last_name]).to eq('SmithJones')
      end

      it 'reads a value in another encoding as text' do
        latin1 = 'José'.encode(Encoding::ISO_8859_1)

        expect(mapped_raw(last_name: latin1).params[:last_name]).to eq('Jose')
      end

      it 'treats a field as missing, without raising or leaking it, when transliteration raises' do
        allow_any_instance_of(UspsInPersonProofing::Transliterator)
          .to receive(:transliterate).and_raise(ArgumentError, 'FAKEY')

        mapped = nil
        expect { mapped = mapped_raw }.not_to raise_error

        expect(mapped.missing_fields).to eq(%i[first_name last_name street_address_line1 city])
        expect(mapped.inspect).not_to include('FAKEY')
      end
    end

    it 'never raises for odd strings' do
      [
        "\u0000", "\xFF".dup.force_encoding('BINARY'), "\xFF".dup.force_encoding('UTF-8'),
        "\u202E", '?' * 50
      ].each do |value|
        expect { mapped_raw(first_name: value, address1: value, city: value) }.not_to raise_error
      end
    end

    {
      first_name: :first_name,
      last_name: :last_name,
      dob: :birth_date,
      address1: :street_address_line1,
      city: :city,
      state: :state,
      zipcode: :zip_code,
    }.each do |pii_key, field|
      it "lists #{field} as missing when #{pii_key} is blank" do
        mapped = mapped_for(pii_key => '')

        expect(mapped.missing_fields).to eq([field])
        expect(mapped.params).not_to have_key(field)
        expect(mapped.params[:country]).to eq('USA')
        expect(mapped.complete?).to eq(false)
      end
    end

    it 'lists all required fields as missing for nil' do
      mapped = described_class.from_pii(nil)

      expect(mapped.missing_fields).to eq(described_class::REQUIRED_FIELDS)
      expect(mapped.params).to eq(country: 'USA')
      expect(mapped.complete?).to eq(false)
    end
  end

  describe 'Mapped serialization' do
    let(:mapped) { mapped_for(dob: nil) }
    let(:pii_values) do
      ['FAKEY', 'MCFAKERSON', '1 FAKE RD', 'GREAT FALLS', '59010', '1938', 'MT', 'USA']
    end

    it 'keeps #params for the client call' do
      expect(mapped.params[:first_name]).to eq('FAKEY')
      expect(mapped.complete?).to eq(false)
    end

    it 'exposes only missing_fields through every serializer' do
      outputs = {
        to_json: mapped.to_json,
        as_json: mapped.as_json.to_s,
        to_h: mapped.to_h.to_s,
        inspect: mapped.inspect,
        to_s: mapped.to_s,
        deconstruct_keys: mapped.deconstruct_keys(nil).to_s,
        deconstruct: mapped.deconstruct.to_s,
        pretty_inspect: mapped.pretty_inspect,
        json_generate: JSON.generate(mapped),
      }

      outputs.each do |name, output|
        expect(output).to include('birth_date'), "#{name} lacks missing_fields"
        pii_values.each do |value|
          expect(output).not_to include(value), "#{name} includes #{value}"
        end
      end
      expect(mapped.to_h).to eq(missing_fields: [:birth_date])
      expect(mapped.deconstruct_keys(nil)).to eq(missing_fields: [:birth_date])
    end

    it 'does not pattern match on params' do
      matched = case mapped
                in { params: } then params
                else :no_match
                end

      expect(matched).to eq(:no_match)
    end
  end

  describe 'Mapped#inspect' do
    it 'shows only the missing fields and no PII' do
      mapped = mapped_for(dob: nil)
      inspected = mapped.inspect

      expect(inspected).to include('birth_date')
      [
        'FAKEY', 'MCFAKERSON', '1 FAKE RD', 'GREAT FALLS', '59010', '1938', 'MT', 'USA'
      ].each do |value|
        expect(inspected).not_to include(value)
        expect(mapped.to_s).not_to include(value)
      end
    end
  end
end
