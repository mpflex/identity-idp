require 'rails_helper'

RSpec.describe 'accounts/_veteran_status.html.erb' do
  let(:user) { create(:user) }
  let(:locked) { false }
  let(:nds) { false }
  let(:checked_at) { 2.hours.ago.change(usec: 0) }
  let(:presenter) do
    AccountShowPresenter.new(
      user:, decrypted_pii: nil, locked_for_session: locked,
      sp_session_request_url: nil, sp_name: nil, authn_context: nil
    )
  end

  before do
    allow(IdentityConfig.store).to receive(:va_lighthouse_verification_enabled).and_return(true)
    allow(view).to receive(:nds_layout?).and_return(nds)
    create(:profile, :active, user:, verified_at: 1.day.ago)
    assign(:presenter, presenter)
  end

  def seed_pair(reason: nil, history_trait: nil, rating_trait: nil, rating: true)
    create(:user_consent_veteran_status, user:)
    create(
      :veteran_status_result, user:, checked_at:,
                              source: VeteranStatus::LighthouseVerificationClient::STATUS_SOURCE,
                              result: { status: reason ? :not_confirmed : :confirmed, reason: }
    )
    create(:veteran_service_history_result, *[history_trait].compact, user:, checked_at:)
    return unless rating

    create(:veteran_disability_rating_result, *[rating_trait].compact, user:, checked_at:)
  end

  def render_card
    render partial: 'accounts/veteran_status'
  end

  def expect_check_form(button_key)
    expect(rendered).to have_css("form[action='#{account_veteran_status_path}'][method=post]")
    expect(rendered).to have_css(
      'input[type=checkbox][name="veteran_status[retrieve_consent]"][value="1"][required]',
    )
    expect(rendered).to have_css(
      'input[type=hidden][name="veteran_status[retrieve_consent]"][value="0"]', visible: :all
    )
    expect(rendered).to have_button(t(button_key))
  end

  it 'explains the VA consent flow without requiring a profile PII cache' do
    render_card
    expect(rendered).to have_content(t('account.veteran_status.intro'))
    expect_check_form('account.veteran_status.check')
    expect(rendered).not_to have_link(t('account.veteran_status.revoke.link'))
  end

  [false, true].each do |bucket|
    context "with a current pair, NDS=#{bucket}" do
      let(:nds) { bucket }

      it 'shows status, history and one point-in-time timestamp without sensitive attributes' do
        seed_pair
        render_card
        expect(rendered).to have_content(t('account.veteran_status.confirmed.description'))
        ['Army', 'Air Force', 'E04', 'E06', 'honorable'].each do |value|
          expect(rendered).to have_content(value)
        end
        expect(rendered).to have_content(
          t('account.veteran_status.service_history.summary_heading'),
        )
        expect(rendered).to have_content(t('account.veteran_status.service_history.deployments'))
        expect(rendered).to have_css(
          "lg-time[data-timestamp='#{checked_at.utc.iso8601}']",
          count: 1,
        )
        expect_check_form('account.veteran_status.check_again')
        document = Nokogiri::HTML.fragment(rendered)
        attributes = document.css('*').flat_map { |node| node.attribute_nodes.map(&:value) }
        attributes.each do |value|
          %w[Army Air\ Force E04 E06 honorable confirmed].each do |sensitive|
            expect(value).not_to include(sensitive)
          end
        end
        expect(rendered).not_to include('Mockfirst', 'Mocklast', 'QAT', 'SEPARATION REASON')
        header = document.at_css('.grid-row.margin-bottom-2')
        expect(header.at_css('.grid-col-auto').text)
          .to include(t('account.veteran_status.confirmed.badge'))
      end

      it 'keeps the accessible removal modal outside every other form' do
        seed_pair
        render_card
        document = Nokogiri::HTML.fragment(rendered)
        dialog = document.at_css('lg-modal.veteran-status-revoke-modal > dialog')
        expect(document.at_css("##{dialog['aria-labelledby']}").text)
          .to include(t('account.veteran_status.revoke.heading'))
        expect(document.at_css("##{dialog['aria-describedby']}").text).to include(
          t('account.veteran_status.revoke.description', app_name: APP_NAME),
        )
        expect(dialog.at_css('button[type=button][autofocus][data-dismiss]')).to be_present
        expect(document.css('form form')).to be_empty
        expect(document.css('form').size).to eq(2)
        expect(dialog.at_css('input[name=_method]')['value']).to eq('delete')
      end
    end
  end

  VeteranStatusResult::STORABLE_REASONS.each do |reason|
    it "shows the #{reason} explanation only as text" do
      seed_pair(reason:)
      render_card
      expect(rendered).to have_content(t('account.veteran_status.not_confirmed.disclaimer'))
      expect(rendered).to have_content(
        t("account.veteran_status.not_confirmed.#{reason.downcase}.description"),
      )
      document = Nokogiri::HTML.fragment(rendered)
      expect(document.at_css('.grid-col-auto').text)
        .to include(t('account.veteran_status.not_confirmed.badge'))
      attributes = document.css('*').flat_map { |node| node.attribute_nodes.map(&:value) }
      expect(attributes.join).not_to include(reason, 'not_confirmed')
    end
  end

  { empty: 'empty', not_found: 'not_found' }.each do |trait, key|
    it "distinguishes #{trait} history from a request failure" do
      seed_pair(history_trait: trait)
      render_card
      expect(rendered).to have_content(t("account.veteran_status.service_history.#{key}"))
      expect_check_form('account.veteran_status.check_again')
    end
  end

  context 'when disability rating is disabled (the default)' do
    it 'does not call the rating presenter or display an existing corrupt matching rating' do
      seed_pair
      user.veteran_disability_rating_result.update_column(
        :encrypted_result, 'synthetic corrupt ciphertext'
      )
      expect(presenter).not_to receive(:veteran_disability_rating_result)
      expect(VeteranDisabilityRatingResult).not_to receive(:find_by)

      render_card

      expect(rendered).to have_content('Army')
      expect(rendered).not_to have_content(t('account.veteran_status.disability_rating.heading'))
      expect(rendered).to have_content(
        t('account.veteran_status.retrieve_consent', app_name: APP_NAME),
      )
    end
  end

  describe 'the disability rating when enabled' do
    before do
      allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
        .and_return(true)
    end

    it 'explains that rating is requested in the intro and consent' do
      render_card

      expect(rendered).to have_content(t('account.veteran_status.intro_with_disability_rating'))
      expect(rendered).to have_content(
        t('account.veteran_status.retrieve_consent_with_disability_rating', app_name: APP_NAME),
      )
    end

    it 'shows the combined rating as text only' do
      seed_pair
      render_card
      document = Nokogiri::HTML.fragment(rendered)
      section = document.at_css('section[aria-labelledby=veteran-disability-rating-heading]')
      expect(section.at_css('h3').text)
        .to eq(t('account.veteran_status.disability_rating.heading'))
      expect(section.at_css('dt').text)
        .to eq(t('account.veteran_status.disability_rating.combined'))
      expect(section.at_css('dd').text)
        .to eq(t('account.veteran_status.disability_rating.percentage', rating: 70))
      attributes = section.xpath('descendant-or-self::*')
        .flat_map { |node| node.attribute_nodes.map(&:value) }
      expect(attributes.join).not_to include('70')
      expect(rendered).not_to include('Service Connected', 'mock-icn', '2017-04-01')
    end

    it 'shows a zero rating as a percentage rather than no rating on record' do
      seed_pair(rating: false)
      result = VeteranStatus::DisabilityRatingResult.from_response_body(
        { 'data' => { 'attributes' => { 'combined_disability_rating' => 0 } } }, checked_at:
      )
      create(:veteran_disability_rating_result, user:, checked_at:, result:)

      render_card

      expect(rendered).to have_css(
        'section[aria-labelledby=veteran-disability-rating-heading] dd',
        text: t('account.veteran_status.disability_rating.percentage', rating: 0),
      )
      expect(rendered).not_to have_content(t('account.veteran_status.disability_rating.none'))
    end

    { no_rating: 'none', not_found: 'not_found' }.each do |trait, key|
      it "distinguishes a #{trait} rating from a request failure" do
        seed_pair(rating_trait: trait)
        render_card
        expect(rendered).to have_content(t("account.veteran_status.disability_rating.#{key}"))
        expect(rendered)
          .not_to have_css('section[aria-labelledby=veteran-disability-rating-heading] dl')
      end
    end

    it 'leaves the section out when the snapshot has no rating' do
      seed_pair(rating: false)
      render_card
      expect(rendered).to have_content('Army')
      expect(rendered).not_to have_content(t('account.veteran_status.disability_rating.heading'))
    end
  end

  it 'does not claim a legacy status and new history are one refresh' do
    seed_pair
    user.veteran_status_result.update!(source: VeteranStatus::ConfirmationResult::SOURCE)
    render_card
    expect(rendered).not_to have_content('Army')
    expect(rendered).not_to have_css('lg-time')
    expect_check_form('account.veteran_status.check')
    expect(rendered).to have_link(t('account.veteran_status.revoke.link'))
  end

  it 'renders missing fields as not provided rather than inferring values' do
    seed_pair
    history = user.veteran_service_history_result
    result = VeteranStatus::ServiceHistoryResult.from_response_body(
      { 'data' => [{ 'attributes' => {} }] }, checked_at:
    )
    history.update!(result:)
    render_card
    expect(rendered).to have_content(t('account.veteran_status.service_history.not_provided'))
  end

  context 'with a locked session' do
    let(:locked) { true }

    it 'offers reauthentication and removal without decrypting any result' do
      seed_pair
      expect(VeteranStatus::StoredVerification).not_to receive(:new)
      render_card
      expect(rendered).to have_css("form[action='#{account_reauthentication_path}'][method=post]")
      expect(rendered).not_to have_css('input[type=checkbox]')
      expect(rendered).not_to have_css('lg-time')
      expect(rendered).not_to have_content('Army')
      expect(rendered).not_to have_content(t('account.veteran_status.disability_rating.heading'))
      expect(rendered).to have_link(t('account.veteran_status.revoke.link'))
    end
  end
end
