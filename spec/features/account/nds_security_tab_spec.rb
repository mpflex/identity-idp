require 'rails_helper'

RSpec.feature 'NDS account Security tab' do
  let(:user) { create(:user, :fully_registered, :with_backup_code) }

  before do
    allow(IdentityConfig.store).to receive(:ui_test_bucket_params_enabled).and_return(true)
  end

  def visit_security_tab
    sign_in_and_2fa_user(user)
    visit account_two_factor_authentication_path(ui_test_bucket: 'nds')
    expect(page).to have_css('.account-shell .auth-methods')
  end

  def manage_label(prefix_key, name)
    [t(prefix_key), name].join(': ')
  end

  scenario 'without javascript, Manage opens the manage page' do
    configuration = create(:webauthn_configuration, user:)

    visit_security_tab
    click_link manage_label(
      'two_factor_authentication.webauthn_roaming.manage_accessible_label',
      configuration.name,
    )

    expect(page).to have_current_path(edit_webauthn_path(id: configuration.id))
  end

  scenario 'deleting backup codes returns to the account with the flash in the shell' do
    visit_security_tab
    click_link t('forms.buttons.delete'), href: backup_code_delete_path
    click_button t('account.index.backup_code_confirm_delete')

    expect(page).to have_css('.account-shell__flash', text: t('notices.backup_codes_deleted'))
    expect(user.reload.backup_code_configurations).to be_empty
  end

  scenario 'renaming on the manage page' do
    configuration = create(:auth_app_configuration, user:)

    visit_security_tab
    visit edit_auth_app_path(id: configuration.id)
    expect(page).to have_css('header.account-header')
    fill_in t('nds.totp_setup.new.nickname_label'), with: 'new name'
    click_button t('components.manageable_authenticator.save')

    expect(page).to have_current_path(account_path)
    expect(page).to have_content(t('two_factor_authentication.auth_app.renamed'))
    expect(configuration.reload.name).to eq('new name')
  end

  scenario 'a duplicate nickname on the manage page shows the error on the field' do
    configuration = create(:auth_app_configuration, user:)
    create(:auth_app_configuration, user:, name: 'existing')

    visit_security_tab
    visit edit_auth_app_path(id: configuration.id)
    fill_in t('nds.totp_setup.new.nickname_label'), with: 'existing'
    click_button t('components.manageable_authenticator.save')

    expect(page).to have_css(
      '.usa-input__error',
      text: t('errors.manage_authenticator.unique_name_error'),
    )
    expect(page).to have_field(t('nds.totp_setup.new.nickname_label'), with: 'existing')
    expect(page).to have_content(t('errors.manage_authenticator.unique_name_error'), count: 1)
    expect(page).to have_title(/#{t('nds.mfa_setup.options.auth_app')}/)
  end

  scenario 'Cancel on the manage page returns to the Security tab' do
    configuration = create(:auth_app_configuration, user:)

    visit_security_tab
    visit edit_auth_app_path(id: configuration.id)
    click_link t('links.cancel')

    expect(page).to have_current_path(account_two_factor_authentication_path)
    expect(page).to have_css('.account-shell .auth-methods')
  end

  scenario 'a user with no phone can add one from the Security tab' do
    sign_in_and_2fa_user(user)
    user.phone_configurations.destroy_all
    visit account_two_factor_authentication_path(ui_test_bucket: 'nds')
    expect(page).to have_css('.account-shell .auth-methods')
    click_link t('account.index.phone_add')

    expect(page).to have_current_path(phone_setup_path)
  end

  scenario 'deleting on the manage page' do
    configuration = create(:piv_cac_configuration, user:)

    visit_security_tab
    visit edit_piv_cac_path(id: configuration.id)
    click_button t('components.manageable_authenticator.delete')

    expect(page).to have_current_path(account_path)
    expect(page).to have_content(t('two_factor_authentication.piv_cac.deleted'))
    expect(user.reload.piv_cac_configurations).to be_empty
  end

  # The NDS layout's session timeout ping logs a querySelectorAll TypeError on main.
  context 'with javascript enabled', :js, allow_browser_log: true do
    scenario 'renaming a security key in place' do
      configuration = create(:webauthn_configuration, user:)

      visit_security_tab
      click_button manage_label(
        'two_factor_authentication.webauthn_roaming.manage_accessible_label',
        configuration.name,
      )

      expect(page).to have_field(
        t('nds.dashboard_security.webauthn_nickname'),
        with: configuration.name,
      )
      expect(page).not_to have_css('.auth-methods__row-text', text: configuration.name)
      fill_in t('nds.dashboard_security.webauthn_nickname'), with: 'new name'
      click_button t('components.manageable_authenticator.save')

      expect(page).to have_content(t('two_factor_authentication.webauthn_roaming.renamed'), wait: 5)
      expect(page).not_to have_field(t('nds.dashboard_security.webauthn_nickname'))
      expect(page).to have_css('.auth-methods__row-text', text: 'new name')
      expect(configuration.reload.name).to eq('new name')
    end

    scenario 'cancelling the in-place editor returns to the row' do
      configuration = create(:auth_app_configuration, user:)
      manage = manage_label(
        'two_factor_authentication.auth_app.manage_accessible_label',
        configuration.name,
      )

      visit_security_tab
      click_button manage
      fill_in t('nds.totp_setup.new.nickname_label'), with: 'not saved'
      click_button t('components.manageable_authenticator.cancel')

      expect(page).not_to have_field(t('nds.totp_setup.new.nickname_label'))
      expect(page).to have_css('.auth-methods__row-text', text: configuration.name)
      expect(page).to have_button(manage)
      expect(configuration.reload.name).not_to eq('not saved')
    end

    scenario 'Delete stays usable after a duplicate nickname error in place' do
      configuration = create(:auth_app_configuration, user:)
      create(:auth_app_configuration, user:, name: 'existing')

      visit_security_tab
      click_button manage_label(
        'two_factor_authentication.auth_app.manage_accessible_label',
        configuration.name,
      )
      fill_in t('nds.totp_setup.new.nickname_label'), with: 'existing'
      click_button t('components.manageable_authenticator.save')

      expect(page).to have_content(t('errors.manage_authenticator.unique_name_error'), wait: 5)
      delete_button = find_button(t('components.manageable_authenticator.delete'))
      expect(delete_button['aria-disabled']).to be_nil
      expect(page).not_to have_css(
        '.manageable-authenticator__delete-button.spinner-button--spinner-active',
      )
    end

    scenario 'reauthenticating from Manage returns to the Security tab with the editor open' do
      configuration = create(:auth_app_configuration, user:)

      visit_security_tab
      expire_reauthn_window
      visit account_two_factor_authentication_path
      click_button manage_label(
        'two_factor_authentication.auth_app.manage_accessible_label',
        configuration.name,
      )

      expect(page).to have_current_path(login_two_factor_options_path)
      # The NDS options page submits when an option card is clicked.
      click_button 'two_factor_options_form_selection_sms'
      fill_in_code_with_last_phone_otp
      click_button t('forms.buttons.continue')

      expect(page).to have_current_path(account_two_factor_authentication_path, ignore_query: true)
      expect(page).to have_css('.account-shell .auth-methods')
      expect(page).to have_field(t('nds.totp_setup.new.nickname_label'), with: configuration.name)
    end

    scenario 'deleting a passkey in place' do
      configuration = create(:webauthn_configuration, :platform_authenticator, user:)

      visit_security_tab
      click_button manage_label(
        'two_factor_authentication.webauthn_platform.manage_accessible_label',
        configuration.name,
      )
      accept_confirm(wait: 5) { click_button t('components.manageable_authenticator.delete') }

      expect(page).to have_content(
        t('two_factor_authentication.webauthn_platform.deleted'),
        wait: 5,
      )
      expect(page).not_to have_content(configuration.name)
      expect(user.reload.webauthn_configurations).to be_empty
    end
  end
end
