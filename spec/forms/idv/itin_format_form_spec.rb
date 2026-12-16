require 'rails_helper'

RSpec.describe Idv::ItinFormatForm do
  let(:incoming_itin) { nil }

  subject { Idv::ItinFormatForm.new(incoming_itin) }

  describe '#submit' do
    context 'when the form is valid' do
      it 'succeeds with a valid itin' do
        result = subject.submit(itin: '900-70-1234')

        expect(result).to be_kind_of(FormResponse)
        expect(result.success?).to eq(true)
        expect(result.errors).to be_empty
      end

      it 'succeeds with an itin without dashes' do
        expect(subject.submit(itin: '900701234').success?).to eq(true)
      end
    end

    context 'when the form is invalid' do
      it 'fails with a malformed itin' do
        result = subject.submit(itin: 'abc')

        expect(result.success?).to eq(false)
        expect(result.errors).to include(:itin)
      end

      it 'fails with an itin that does not start with 9' do
        result = subject.submit(itin: '123-45-6789')

        expect(result.success?).to eq(false)
        expect(result.errors[:itin]).to include(t('idv.errors.pattern_mismatch.itin_start'))
      end

      it 'fails with a blank itin' do
        result = subject.submit(itin: nil)

        expect(result.success?).to eq(false)
        expect(result.errors).to include(:itin)
      end
    end
  end

  describe '#updating_itin?' do
    it 'is false without an incoming itin' do
      expect(subject.updating_itin?).to eq(false)
    end

    context 'with an incoming itin' do
      let(:incoming_itin) { '900-70-1234' }

      it 'is true' do
        expect(subject.updating_itin?).to eq(true)
      end
    end
  end
end
