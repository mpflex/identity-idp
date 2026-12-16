require 'rails_helper'

RSpec.feature 'ssn/itin step', :js do
  include IdvStepHelper
  include DocAuthHelper

  describe 'when itin is enabled' do
    before do
      allow(IdentityConfig.store).to receive(:idv_itin_enabled_percentage).and_return(100)

      reload_ab_tests
      sign_in_and_2fa_user
      complete_doc_auth_steps_before_ssn_step
    end

    context 'when the ssn tab is selected' do
      it 'displays the ssn content' do
        expect(page).to have_button('SSN', class: 'usa-button usa-button--big')
        expect(page).to have_text(t('doc_auth.headings.ssn'))
        expect(page).to have_text(t('doc_auth.info.ssn'))
        expect(page).to have_text(t('doc_auth.headings.no_ssn_or_itin'))
        expect(page).to have_text(t('doc_auth.info.no_ssn_or_itin'))
        expect(page).to have_field('doc_auth[ssn]')

        expect(page).to have_button('ITIN', class: 'usa-button--outline')
        expect(page).not_to have_text(t('doc_auth.headings.itin'))
        expect(page).not_to have_field('doc_auth[itin]')
      end
    end

    context 'when the itin tab is selected' do
      before do
        click_button 'ITIN'
      end

      it 'displays the ITIN content' do
        expect(page).to have_button('ITIN', class: 'usa-button usa-button--big')
        expect(page).to have_text(t('doc_auth.headings.itin'))
        expect(page).to have_text(t('doc_auth.info.itin'))
        expect(page).to have_text(t('doc_auth.headings.no_ssn_or_itin'))
        expect(page).to have_text(t('doc_auth.info.no_ssn_or_itin'))
        expect(page).to have_field('doc_auth[itin]')

        expect(page).to have_button('SSN', class: 'usa-button--outline')
        expect(page).not_to have_text(t('doc_auth.headings.ssn'))
        expect(page).not_to have_field('doc_auth[ssn]')
      end
    end
  end

  describe 'when itin is disabled' do
    before do
      allow(IdentityConfig.store).to receive(:idv_itin_enabled_percentage).and_return(0)

      reload_ab_tests
      sign_in_and_2fa_user
      complete_doc_auth_steps_before_ssn_step
    end

    it 'displays the original SSN page without ssn/itin tab panel' do
      expect(page).to have_text(t('doc_auth.headings.ssn'))
      expect(page).to have_text(t('doc_auth.info.ssn'))
      expect(page).to have_text(t('doc_auth.info.no_ssn'))
      expect(page).to have_field('doc_auth[ssn]')

      expect(page).not_to have_button('ITIN')
      expect(page).not_to have_text(t('doc_auth.headings.no_ssn_or_itin'))
      expect(page).not_to have_text(t('doc_auth.info.no_ssn_or_itin'))
      expect(page).not_to have_text(t('doc_auth.headings.itin'))
      expect(page).not_to have_field('doc_auth[itin]')
      expect(page).not_to have_button('SSN')
    end
  end
end
