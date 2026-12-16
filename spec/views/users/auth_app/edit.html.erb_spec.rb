require 'rails_helper'

RSpec.describe 'users/auth_app/edit.html.erb' do
  include Devise::Test::ControllerHelpers

  let(:nickname) { 'Example' }
  let(:configuration) { create(:auth_app_configuration, name: nickname) }
  let(:user) { create(:user, auth_app_configurations: [configuration]) }
  let(:form) do
    TwoFactorAuthentication::AuthAppUpdateForm.new(
      user:,
      configuration_id: configuration.id,
    )
  end

  subject(:rendered) { render }

  before do
    allow(view).to receive(:nds_layout?).and_return(false)
    @form = form
  end

  it 'renders form to update configuration' do
    expect(rendered).to have_selector(
      "form[action='#{auth_app_path(id: configuration.id)}'] input[name='_method'][value='put']",
      visible: false,
    )
  end

  it 'initializes form with configuration values' do
    expect(rendered).to have_field(
      t('two_factor_authentication.auth_app.nickname'),
      with: nickname,
    )
  end

  it 'has labelled form with button to delete configuration' do
    expect(rendered).to have_button_to_with_accessibility(
      t('two_factor_authentication.auth_app.delete'),
      auth_app_path(id: configuration.id),
    )
  end

  describe 'delete button bucket-conditional rendering' do
    context 'legacy bucket' do
      it 'renders origin/main danger classes, no nds variant modifier' do
        expect(rendered).to have_css('.usa-button--danger.usa-button--big.usa-button--wide')
        expect(rendered).not_to have_css('.usa-button--secondary, .usa-button--quaternary')
      end
    end

    context 'nds bucket' do
      before { allow(view).to receive(:nds_layout?).and_return(true) }

      it 'renders the Figma red text delete button, dropping legacy size classes' do
        expect(rendered).to have_css('.usa-button--tertiary.account__danger-action')
        expect(rendered).not_to have_css('.usa-button--danger')
        expect(rendered).not_to have_css('.usa-button--big')
        expect(rendered).not_to have_css('.usa-button--wide')
      end
    end
  end

  it 'does not render the NDS manage page in the default layout' do
    expect(rendered).not_to have_css('.auth--form-page')
    expect(view.content_for?(:nds_account_header)).to eq(false)
  end

  context 'in the NDS layout' do
    before do
      allow(view).to receive(:nds_layout?).and_return(true)
    end

    it 'renders the Figma section heading in the signed-in header' do
      expect(rendered).to have_css('.auth--form-page h1', text: t('nds.mfa_setup.options.auth_app'))
      expect(view.content_for?(:nds_account_header)).to eq(true)
    end

    it 'renders the nickname form, which still submits a PUT' do
      expect(rendered).to have_css(
        "form#manage-authenticator-form[action='#{auth_app_path(id: configuration.id)}'] " \
        "input[name='_method'][value='put']",
        visible: false,
      )
      expect(rendered).to have_field(t('nds.totp_setup.new.nickname_label'), with: nickname)
      expect(rendered).to have_css(
        "#manage-authenticator-form input.usa-input__control[name='form[name]']",
      )
    end

    it 'renders the save button for the nickname form' do
      expect(rendered).to have_css(
        "button[type='submit'][form='manage-authenticator-form'].usa-button",
        text: t('components.manageable_authenticator.save'),
      )
    end

    it 'renders the labelled delete button, which still submits a DELETE' do
      expect(rendered).to have_button_to_with_accessibility(
        t('components.manageable_authenticator.delete'),
        auth_app_path(id: configuration.id),
        t('two_factor_authentication.auth_app.delete'),
      )
      expect(rendered).to have_css(
        "form[action='#{auth_app_path(id: configuration.id)}'] " \
        "input[name='_method'][value='delete']",
        visible: false,
      )
      expect(rendered).to have_css(
        'button.usa-button--tertiary.account__danger-action',
        text: t('components.manageable_authenticator.delete'),
      )
    end

    it 'renders a tertiary Cancel link back to the Security tab' do
      expect(rendered).to have_link(
        t('links.cancel'),
        href: account_two_factor_authentication_path,
        class: %w[usa-button usa-button--tertiary],
      )
    end

    it 'titles the page with the heading' do
      rendered

      expect(view.content_for(:title)).to eq(t('nds.mfa_setup.options.auth_app'))
    end

    it 'renders a flash error without a nickname error' do
      flash.now[:error] = 'Something went wrong'

      expect(rendered).to have_css('.usa-alert--error', text: 'Something went wrong', count: 1)
    end

    it 'ties a nickname error to the field' do
      message = t('errors.manage_authenticator.unique_name_error')
      form.errors.add(:name, :duplicate, message:)

      expect(rendered).to have_css(
        "input[aria-invalid='true'][aria-describedby~='form_name_nds_error']",
      )
      expect(rendered).to have_css('#form_name_nds_error', text: message)
    end

    it 'shows a nickname error once, on the field, not again in a flash alert' do
      message = t('errors.manage_authenticator.unique_name_error')
      form.errors.add(:name, :duplicate, message:)
      flash.now[:error] = message

      expect(rendered).to have_content(message, count: 1)
      expect(rendered).not_to have_css('.usa-alert')
      expect(view.content_for?(:skip_layout_flash)).to eq(true)
    end
  end
end
