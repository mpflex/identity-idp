require 'rails_helper'

RSpec.feature 'NDS look and feel for allowlisted service providers' do
  include SamlAuthHelper
  include OidcAuthHelper

  let(:cookie_jar) { page.driver.browser.rack_mock_session.cookie_jar }
  let(:allowed_issuers) do
    [
      OidcAuthHelper::OIDC_IAL1_ISSUER,
      SamlAuthHelper::SP_ISSUER,
    ]
  end

  before do
    Capybara.reset_sessions!
    allow(IdentityConfig.store).to receive(:nds_look_and_feel_allowed_sp_issuers)
      .and_return(allowed_issuers)
  end

  scenario 'an allowed OIDC integration uses the NDS layout' do
    visit_idp_from_sp_with_ial1(:oidc)

    expect(page).to have_css('link[href*="nds_application"]', visible: :all)
  end

  scenario 'an allowed SAML integration uses the NDS layout' do
    visit_idp_from_sp_with_ial1(:saml)

    expect(page).to have_css('link[href*="nds_application"]', visible: :all)
  end

  scenario 'a browser arriving through another SP keeps the legacy layout' do
    allow(IdentityConfig.store).to receive(:nds_look_and_feel_allowed_sp_issuers)
      .and_return([OidcAuthHelper::OIDC_IAL1_ISSUER])

    visit_idp_from_sp_with_ial1(:saml)

    expect(page).not_to have_css('link[href*="nds_application"]', visible: :all)
  end

  scenario 'a browser moved to NDS keeps it for another SP until the user opts out' do
    allow(IdentityConfig.store).to receive(:nds_look_and_feel_allowed_sp_issuers)
      .and_return([OidcAuthHelper::OIDC_IAL1_ISSUER])

    visit_idp_from_sp_with_ial1(:oidc)
    visit_idp_from_sp_with_ial1(:saml)

    expect(page).to have_css('link[href*="nds_application"]', visible: :all)

    click_button t('nds.footer.switch_to_legacy')
    visit_idp_from_sp_with_ial1(:oidc)

    expect(page).not_to have_css('link[href*="nds_application"]', visible: :all)
  end

  scenario 'an allowlisted SP does not override a user opt-out' do
    cookie_jar[:nds_layout] = 'opt_out'

    visit_idp_from_sp_with_ial1(:oidc)

    expect(page).not_to have_css('link[href*="nds_application"]', visible: :all)
  end
end
