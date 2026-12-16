require 'rails_helper'

RSpec.describe 'Telephony translations' do
  let(:contents) { path.read }
  let(:avoidable_unicode_characters) do
    {
      'non-breaking space (U+00A0)' => "\u00A0",
      'zero-width space (U+200B)' => "\u200B",
      'non-breaking hyphen (U+2011)' => "\u2011",
      'en dash (U+2013)' => "\u2013",
      'em dash (U+2014)' => "\u2014",
      'left single quotation mark (U+2018)' => "\u2018",
      'right single quotation mark (U+2019)' => "\u2019",
      'left double quotation mark (U+201C)' => "\u201C",
      'right double quotation mark (U+201D)' => "\u201D",
      'ellipsis (U+2026)' => "\u2026",
      'narrow non-breaking space (U+202F)' => "\u202F",
      'word joiner (U+2060)' => "\u2060",
      'zero-width non-breaking space (U+FEFF)' => "\uFEFF",
    }
  end

  Rails.root.glob('config/locales/telephony/*.yml').each do |translation_path|
    context translation_path.basename.to_s do
      let(:path) { translation_path }

      it 'does not contain avoidable Unicode characters', :aggregate_failures do
        avoidable_unicode_characters.each do |description, character|
          expect(contents).not_to include(character), description
        end
      end
    end
  end
end
