require 'rails_helper'

RSpec.feature 'VA verification account card' do
  let(:user) { create(:user, :fully_registered) }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_enabled).and_return(true)
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_mock_enabled)
      .and_return(true)
    create(
      :profile, :active, user:, pii: Idp::Constants::MOCK_IDV_APPLICANT_WITH_PHONE,
                         verified_at: 1.day.ago
    )
  end

  def consent_label
    suffix = if IdentityConfig.store.va_lighthouse_disability_rating_enabled
               '_with_disability_rating'
             end
    t("account.veteran_status.retrieve_consent#{suffix}", app_name: APP_NAME)
  end

  def fetch_from_va(scenario = 'found', refresh: false)
    check consent_label
    click_button t("account.veteran_status.#{refresh ? 'check_again' : 'check'}")
    expect(page).to have_current_path(test_va_oauth_authorize_path, ignore_query: true)
    choose scenario.humanize
    click_button 'Approve'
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

    it 'retrieves through VA approval, cancels removal, then deletes every saved result' do
      sign_in_live_with_2fa(user)
      visit account_path
      fetch_from_va
      expect(page).to have_content(t('account.veteran_status.confirmed.description'))
      expect(page).to have_content('Army')
      expect(page).to have_content('Air Force')
      expect(page).to have_content(t('account.veteran_status.flash.service_history_checked'))
      expect(page).not_to have_content(t('account.veteran_status.disability_rating.heading'))
      expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
      click_link t('account.veteran_status.revoke.link')
      expect(page).to have_current_path(account_veteran_status_revoke_path)
      click_link t('links.cancel')
      expect(page).to have_current_path(account_path)
      expect(VeteranServiceHistoryResult.exists?(user_id: user.id)).to eq(true)
      click_link t('account.veteran_status.revoke.link')
      click_button t('account.veteran_status.revoke.submit')
      expect(page).to have_current_path(account_path)
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(false)
      expect(VeteranServiceHistoryResult.exists?(user_id: user.id)).to eq(false)
      expect(VeteranDisabilityRatingResult.exists?(user_id: user.id)).to eq(false)
      expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
      expect(page).to have_button(t('account.veteran_status.check'))
    end

    {
      'not_identifiable' => 'person_not_found',
      'not_title_38' => 'not_title_38',
      'more_research_required' => 'more_research_required',
      'not_confirmed_error' => 'error',
    }.each do |scenario, reason|
      it "shows VA's #{reason} outcome without treating it as not-a-veteran" do
        sign_in_live_with_2fa(user)
        visit account_path
        fetch_from_va(scenario)
        expect(page).to have_content(t('account.veteran_status.not_confirmed.disclaimer'))
        expect(page).to have_content(
          t("account.veteran_status.not_confirmed.#{reason}.description"),
        )
        expect(page).to have_content(t("account.veteran_status.not_confirmed.#{reason}.next_step"))
      end
    end

    it 'distinguishes successful empty history from a failed lookup' do
      sign_in_live_with_2fa(user)
      visit account_path
      fetch_from_va('no_service_history')
      expect(page).to have_content(t('account.veteran_status.service_history.empty'))
      expect(page).to have_content(t('account.veteran_status.confirmed.description'))
    end

    context 'when disability rating is enabled' do
      before do
        allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
          .and_return(true)
      end

      it 'replaces a previous rating with no rating on record, then removes the whole snapshot' do
        sign_in_live_with_2fa(user)
        visit account_path
        fetch_from_va
        old_checked_at = user.reload.veteran_disability_rating_result.checked_at
        travel 1.minute
        fetch_from_va('no_disability_rating', refresh: true)
        visit account_path
        expect(page).to have_content(t('account.veteran_status.disability_rating.none'))
        expect(page).not_to have_content(
          t('account.veteran_status.disability_rating.percentage', rating: 70),
        )
        expect(page).not_to have_content(t('account.veteran_status.disability_rating.not_found'))
        expect(page).not_to have_content(t('account.veteran_status.flash.error'))
        expect(page).to have_content(t('account.veteran_status.confirmed.description'))
        expect(page).to have_content('Army')
        rating = user.reload.veteran_disability_rating_result
        expect(rating.checked_at).to be > old_checked_at
        expect(rating.checked_at).to eq(user.veteran_status_result.checked_at)
        expect(rating.checked_at).to eq(user.veteran_service_history_result.checked_at)

        click_link t('account.veteran_status.revoke.link')
        click_button t('account.veteran_status.revoke.submit')
        expect(page).to have_current_path(account_path)
        expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(false)
        expect(VeteranServiceHistoryResult.exists?(user_id: user.id)).to eq(false)
        expect(VeteranDisabilityRatingResult.exists?(user_id: user.id)).to eq(false)
        expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
        expect(page).not_to have_content(t('account.veteran_status.disability_rating.none'))
        expect(page).to have_button(t('account.veteran_status.check'))
      end

      %w[status_error service_history_error disability_rating_error].each do |scenario|
        it "keeps the previous snapshot visible after #{scenario} and allows removal" do
          sign_in_live_with_2fa(user)
          visit account_path
          fetch_from_va
          old_status = user.reload.veteran_status_result.attributes
          old_history = user.veteran_service_history_result.attributes
          old_rating = user.veteran_disability_rating_result.attributes
          travel 1.minute
          fetch_from_va(scenario, refresh: true)
          expect(page).to have_content(t('account.veteran_status.flash.error'))
          expect(page).to have_content('Army')
          expect(user.reload.veteran_status_result.attributes).to eq(old_status)
          expect(user.veteran_service_history_result.attributes).to eq(old_history)
          expect(user.veteran_disability_rating_result.attributes).to eq(old_rating)
          visit account_path
          expect(page).to have_content(t('account.veteran_status.confirmed.description'))
          expect(page).to have_content('Army')
          expect(page).to have_content(
            t('account.veteran_status.disability_rating.percentage', rating: 70),
          )
          click_link t('account.veteran_status.revoke.link')
          click_button t('account.veteran_status.revoke.submit')
          expect(page).to have_current_path(account_path)
          expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(false)
          expect(VeteranServiceHistoryResult.exists?(user_id: user.id)).to eq(false)
          expect(VeteranDisabilityRatingResult.exists?(user_id: user.id)).to eq(false)
          expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
          expect(page).to have_button(t('account.veteran_status.check'))
        end
      end

      it 'shows an initial rating error without saving a partial snapshot' do
        sign_in_live_with_2fa(user)
        visit account_path
        fetch_from_va('disability_rating_error')
        expect(page).to have_content(t('account.veteran_status.flash.error'))
        expect(page).not_to have_content(t('account.veteran_status.disability_rating.none'))
        expect(VeteranStatusResult.where(user:)).to be_empty
        expect(VeteranServiceHistoryResult.where(user:)).to be_empty
        expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
        click_link t('account.veteran_status.revoke.link')
        click_button t('account.veteran_status.revoke.submit')
        expect(page).to have_current_path(account_path)
        expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
        expect(page).to have_button(t('account.veteran_status.check'))
      end
    end

    it 'hides and retains ratings when disabled, refreshes history, then revokes all data' do
      allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
        .and_return(true)
      sign_in_live_with_2fa(user)
      visit account_path
      fetch_from_va
      expect(page).to have_content(
        t('account.veteran_status.flash.service_history_checked_with_disability_rating'),
      )
      expect(page).to have_content(
        t('account.veteran_status.disability_rating.percentage', rating: 70),
      )
      rating = user.reload.veteran_disability_rating_result
      rating.update_column(:encrypted_result, 'synthetic corrupt ciphertext')
      attributes = rating.attributes
      allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
        .and_return(false)

      visit account_path
      expect(page).to have_content('Army')
      expect(page).not_to have_content(t('account.veteran_status.disability_rating.heading'))
      expect(rating.reload.attributes).to eq(attributes)
      travel 1.minute
      fetch_from_va('disability_rating_error', refresh: true)
      expect(page).to have_content(t('account.veteran_status.flash.service_history_checked'))
      expect(page).to have_content('Army')
      expect(page).not_to have_content(t('account.veteran_status.disability_rating.heading'))
      expect(rating.reload.attributes).to eq(attributes)
      expect(user.reload.veteran_service_history_result.checked_at).to be > rating.checked_at

      click_link t('account.veteran_status.revoke.link')
      click_button t('account.veteran_status.revoke.submit')
      expect(page).to have_current_path(account_path)
      expect(VeteranStatusResult.where(user:)).to be_empty
      expect(VeteranServiceHistoryResult.where(user:)).to be_empty
      expect(VeteranDisabilityRatingResult.where(user:)).to be_empty
      expect(UserConsentVeteranStatus.active.where(user:)).to be_empty
    end

    it 'handles denial without fetching or saving a result' do
      sign_in_live_with_2fa(user)
      visit account_path
      check consent_label
      click_button t('account.veteran_status.check')
      click_button 'Deny'
      expect(page).to have_current_path(account_path)
      expect(page).to have_content(t('account.veteran_status.flash.va_denied'))
      expect(VeteranStatusResult.where(user:)).to be_empty
      expect(VeteranServiceHistoryResult.where(user:)).to be_empty
      expect(page).to have_link(t('account.veteran_status.revoke.link'))
    end
  end

  context 'with JavaScript', js: true do
    it 'supports modal focus, Escape, refresh and removal of the whole snapshot' do
      sign_in_live_with_2fa(user)
      visit account_path
      fetch_from_va
      trigger = find('#veteran-status-revoke-trigger')
      trigger.click
      dialog = find('lg-modal.veteran-status-revoke-modal > dialog[open]')
      expect(dialog.find('button[data-dismiss]')).to match_css(':focus')
      page.driver.browser.switch_to.active_element.send_keys(:escape)
      expect(page).not_to have_css('lg-modal.veteran-status-revoke-modal > dialog[open]')
      expect(trigger).to match_css(':focus')
      travel 1.minute
      fetch_from_va('no_service_history', refresh: true)
      expect(page).to have_content(t('account.veteran_status.service_history.empty'))
      find('#veteran-status-revoke-trigger').click
      within('lg-modal.veteran-status-revoke-modal > dialog[open]') do
        click_button t('account.veteran_status.revoke.submit')
      end
      expect(page).to have_button(t('account.veteran_status.check'))
      expect(VeteranStatusResult.exists?(user_id: user.id)).to eq(false)
      expect(VeteranServiceHistoryResult.exists?(user_id: user.id)).to eq(false)
    end
  end
end
