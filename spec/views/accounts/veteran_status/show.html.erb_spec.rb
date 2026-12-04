require 'rails_helper'

RSpec.describe 'accounts/veteran_status/show.html.erb' do
  it 'offers a static, safe confirmation with a genuine DELETE form and cancel link' do
    render
    expect(rendered).to have_css('h1', text: t('account.veteran_status.revoke.heading'))
    expect(rendered).to have_content(
      t(
        'account.veteran_status.revoke.description',
        app_name: APP_NAME,
      ),
    )
    expect(rendered).to have_link(t('links.cancel'), href: account_path)
    expect(rendered).to have_css("form[action='#{account_veteran_status_path}'][method=post]")
    expect(rendered).to have_css('input[name=_method][value=delete]', visible: :all)
    expect(rendered).not_to have_css('form form')
  end
end
