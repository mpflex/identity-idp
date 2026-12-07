require 'rails_helper'

RSpec.describe 'accounts/_veteran_status.html.erb' do
  let(:user) { create(:user) }
  let(:pii) { Pii::Attributes.new_from_hash(Idp::Constants::MOCK_IDV_APPLICANT_WITH_PHONE) }
  let(:locked) { false }
  let(:cached_pii) { pii }
  let(:nds) { false }

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_confirmation_enabled).and_return(true)
    allow(view).to receive(:nds_layout?).and_return(nds)
    create(:profile, :active, user:, verified_at: 1.day.ago)
    assign(
      :presenter, AccountShowPresenter.new(
        user:, decrypted_pii: cached_pii, locked_for_session: locked,
        sp_session_request_url: nil, sp_name: nil, authn_context: nil
      )
    )
  end

  def render_card
    render partial: 'accounts/veteran_status'
  end

  def expect_check_form(button_key)
    expect(rendered).to have_css("form[action='#{account_veteran_status_path}'][method=post]")
    expect(rendered).to have_field(
      t('account.veteran_status.retrieve_consent', app_name: APP_NAME),
      type: 'checkbox', checked: false,
    )
    expect(rendered).to have_css(
      'input[type=checkbox][name="veteran_status[retrieve_consent]"][value="1"][required]',
    )
    expect(rendered).to have_css(
      'input[type=hidden][name="veteran_status[retrieve_consent]"][value="0"]', visible: :all
    )
    expect(rendered).to have_button(t(button_key))
  end

  it 'offers consent and a check when there is no usable result' do
    render_card
    expect(rendered).to have_content(t('account.veteran_status.intro'))
    expect_check_form('account.veteran_status.check')
    expect(rendered).not_to have_link(t('account.veteran_status.revoke.link'))
  end

  it 'offers cleanup even when an unlocked result is unusable' do
    create(:user_consent_veteran_status, user:, created_at: 2.years.ago)
    render_card
    expect_check_form('account.veteran_status.check')
    expect(rendered).to have_link(t('account.veteran_status.revoke.link'))
  end

  [false, true].each do |bucket|
    context "with a confirmed result, NDS=#{bucket}" do
      let(:nds) { bucket }
      let(:checked_at) { 2.hours.ago }

      before do
        create(:user_consent_veteran_status, user:)
        create(:veteran_status_result, user:, checked_at:)
      end

      it 'renders the result and re-check form with an accessible non-nested confirmation modal' do
        render_card
        expect(rendered).to have_content(t('account.veteran_status.confirmed.description'))
        expect(rendered).to have_css(
          "lg-time[data-timestamp='#{checked_at.in_time_zone.utc.iso8601}']",
        )
        expect_check_form('account.veteran_status.check_again')
        expect(rendered).to have_link(
          t('account.veteran_status.revoke.link'),
          href: account_veteran_status_revoke_path,
        )
        document = Nokogiri::HTML.fragment(rendered)
        dialog = document.at_css('lg-modal.veteran-status-revoke-modal > dialog')
        expect(dialog).to be_present
        expect(document.at_css("##{dialog['aria-labelledby']}").text).to include(
          t('account.veteran_status.revoke.heading'),
        )
        expect(document.at_css("##{dialog['aria-describedby']}").text).to include(
          t(
            'account.veteran_status.revoke.description', app_name: APP_NAME
          ),
        )
        expect(dialog.at_css('button[type=button][autofocus][data-dismiss]').text).to include(
          t('links.cancel'),
        )
        form = dialog.at_css("form[action='#{account_veteran_status_path}'][method=post]")
        expect(form.at_css('input[name=_method]')['value']).to eq('delete')
        expect(document.css('form').size).to eq(2)
        expect(document.css('form').map { |node| node.ancestors('form').size }).to all(eq(0))
      end
    end
  end

  VeteranStatusResult::STORABLE_REASONS.each do |reason|
    it "puts the #{reason} badge in the heading row, right-aligned like identity verification" do
      create(:user_consent_veteran_status, user:)
      create(
        :veteran_status_result, :not_confirmed, user:,
                                                result: { status: :not_confirmed, reason: }
      )
      render_card
      header = Nokogiri::HTML.fragment(rendered).at_css('.grid-row.margin-bottom-2')
      expect(header.at_css('h2.grid-col-fill.margin-y-0').text.strip)
        .to eq(t('account.veteran_status.heading'))
      expect(header.at_css('.grid-col-auto').text)
        .to include(t('account.veteran_status.not_confirmed.badge'))
    end
  end

  it 'puts the confirmed badge in the heading row, right-aligned like identity verification' do
    create(:user_consent_veteran_status, user:)
    create(:veteran_status_result, user:)
    render_card
    document = Nokogiri::HTML.fragment(rendered)
    header = document.at_css('.grid-row.margin-bottom-2')
    expect(header.at_css('h2.grid-col-fill.margin-y-0').text.strip)
      .to eq(t('account.veteran_status.heading'))
    expect(header.at_css('.grid-col-auto').text)
      .to include(t('account.veteran_status.confirmed.badge'))
    expect(document.css('h2').first).to eq(header.at_css('h2'))
  end

  it 'shows no badge in the heading row without a result' do
    render_card
    header = Nokogiri::HTML.fragment(rendered).at_css('.grid-row.margin-bottom-2')
    expect(header.at_css('h2').text.strip).to eq(t('account.veteran_status.heading'))
    expect(header.at_css('.grid-col-auto')).to be_nil
  end

  VeteranStatusResult::STORABLE_REASONS.each do |reason|
    it "renders reason-specific content for #{reason} only in visible text" do
      create(:user_consent_veteran_status, user:)
      create(
        :veteran_status_result, :not_confirmed, user:,
                                                result: { status: :not_confirmed, reason: }
      )
      render_card
      expect(rendered).to have_content(t('account.veteran_status.not_confirmed.disclaimer'))
      expect(rendered).to have_content(
        t("account.veteran_status.not_confirmed.#{reason.downcase}.description"),
      )
      expect(rendered).to have_content(
        t("account.veteran_status.not_confirmed.#{reason.downcase}.next_step"),
      )
      expect_check_form('account.veteran_status.check_again')
      document = Nokogiri::HTML.fragment(rendered)
      attributes = document.css('*').flat_map { |node| node.attribute_nodes.map(&:value) }
      sensitive_values = [reason, 'not_confirmed', pii.first_name, pii.last_name, pii.ssn]
      attributes.each do |value|
        sensitive_values.compact.each { |sensitive| expect(value).not_to include(sensitive) }
      end
    end
  end

  [true, false].each do |session_locked|
    context "when the cache is missing, session locked=#{session_locked}" do
      let(:cached_pii) { nil }
      let(:locked) { session_locked }

      it 'renders only the shell, unlock, and safe removal' do
        create(:veteran_status_result, user:)
        expect(VeteranStatus::StoredResult).not_to receive(:new)
        render_card
        path = locked ? account_reauthentication_path : account_veteran_status_unlock_path
        expect(rendered).to have_css("form[action='#{path}'][method=post]")
        expect(rendered).to have_content(t('account.veteran_status.locked.description'))
        expect(rendered).not_to have_css('input[type=checkbox]')
        expect(rendered).not_to have_css('lg-time')
        expect(rendered).to have_link(t('account.veteran_status.revoke.link'))
      end
    end
  end
end
