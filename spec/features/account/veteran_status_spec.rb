require 'rails_helper'

RSpec.feature 'Veteran status account card' do
  let(:user) { create(:user, :fully_registered) }
  let(:trigger) { VeteranStatus::Mock::ConfirmationMockClient::CONFIRMED_LAST_NAME }
  let(:pii) { Idp::Constants::MOCK_IDV_APPLICANT_WITH_PHONE.merge(last_name: trigger) }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_enabled).and_return(true)
    allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_mock_enabled)
      .and_return(true)
    create(:profile, :active, user:, pii:, verified_at: 1.day.ago)
  end

  def check_status
    check t('account.veteran_status.retrieve_consent', app_name: APP_NAME)
    click_button t('account.veteran_status.check')
    expect(page).to have_current_path(account_path)
  end

  context 'without JavaScript' do
    around do |example|
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = original
    end

    it 'checks, safely cancels confirmation, then removes through the DELETE form' do
      sign_in_live_with_2fa(user)
      visit account_path
      check_status
      expect(page).to have_content(t('account.veteran_status.confirmed.description'))
      expect(page).to have_button(t('account.veteran_status.check_again'))
      click_link t('account.veteran_status.revoke.link')
      expect(page).to have_current_path(account_veteran_status_revoke_path)
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(true)
      click_link t('links.cancel')
      expect(page).to have_current_path(account_path)
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(true)
      click_link t('account.veteran_status.revoke.link')
      click_button t('account.veteran_status.revoke.submit')
      expect(page).to have_current_path(account_path)
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(false)
      expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
      expect(page).to have_button(t('account.veteran_status.check'))
    end

    {
      PERSON_NOT_FOUND: 'PERSON_NOT_FOUND_LAST_NAME',
      NOT_TITLE_38: 'NOT_TITLE_38_LAST_NAME',
      MORE_RESEARCH_REQUIRED: 'MORE_RESEARCH_LAST_NAME',
      ERROR: 'NOT_CONFIRMED_ERROR_LAST_NAME',
    }.each do |reason, constant|
      context "with #{reason}" do
        let(:trigger) { VeteranStatus::Mock::ConfirmationMockClient.const_get(constant) }

        it 'shows the reason-specific explanation without disclosing it in navigation' do
          sign_in_live_with_2fa(user)
          visit account_path
          check_status
          expect(page).to have_content(t('account.veteran_status.not_confirmed.disclaimer'))
          expect(page).to have_content(
            t("account.veteran_status.not_confirmed.#{reason.downcase}.description"),
          )
          expect(page).to have_content(
            t("account.veteran_status.not_confirmed.#{reason.downcase}.next_step"),
          )
          expect(page).to have_current_path(account_path)
        end
      end
    end
  end

  context 'with JavaScript', js: true do
    around do |example|
      Capybara.using_wait_time(5) { example.run }
    end

    it 'supports modal focus, cancel, Escape, re-check and successful removal' do
      sign_in_live_with_2fa(user)
      visit account_path
      check_status
      expect(page).to have_content(t('account.veteran_status.confirmed.description'))
      check t('account.veteran_status.retrieve_consent', app_name: APP_NAME)
      click_button t('account.veteran_status.check_again')
      expect(page).to have_content(t('account.veteran_status.confirmed.description'))
      trigger = find('#veteran-status-revoke-trigger')
      trigger.click
      expect(page).to have_current_path(account_path)
      dialog = find('lg-modal.veteran-status-revoke-modal > dialog[open]', wait: 5)
      cancel = dialog.find('button[data-dismiss]')
      expect(cancel).to match_css(':focus')
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(true)
      cancel.click
      expect(page).not_to have_css('lg-modal.veteran-status-revoke-modal > dialog[open]', wait: 5)
      expect(trigger).to match_css(':focus')
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(true)
      trigger.click
      expect(page).to have_css('lg-modal.veteran-status-revoke-modal > dialog[open]', wait: 5)
      page.driver.browser.switch_to.active_element.send_keys(:escape)
      expect(page).not_to have_css('lg-modal.veteran-status-revoke-modal > dialog[open]', wait: 5)
      expect(trigger).to match_css(':focus')
      trigger.click
      within('lg-modal.veteran-status-revoke-modal > dialog[open]') do
        click_button t('account.veteran_status.revoke.submit')
      end
      expect(page).to have_button(t('account.veteran_status.check'), wait: 5)
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(false)
    end
  end
end
