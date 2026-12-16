# frozen_string_literal: true

# Captures a user's consent for an STS (token exchange) actor service provider
# and persists it to the user_consent_sts table.
class StsConsentForm
  include ActiveModel::Model
  include ActionView::Helpers::TranslationHelper

  CONSENT_GIVEN_VALUE = 'consented'

  validate :validate_consent_given

  attr_reader :consent_given

  def initialize(user:, target_issuer:, actor_issuer:)
    @user = user
    @target_issuer = target_issuer
    @actor_issuer = actor_issuer
  end

  def submit(params)
    @consent_given = params[:consent_given] == CONSENT_GIVEN_VALUE

    if valid?
      process_successful_submission
      self.success = true
    else
      self.success = false
    end

    FormResponse.new(success: success, errors: errors)
  end

  private

  attr_accessor :success
  attr_reader :user, :target_issuer, :actor_issuer

  def validate_consent_given
    return if @consent_given

    errors.add(
      :consent_given,
      t('forms.validation.required_checkbox'),
      type: :required_checkbox,
    )
  end

  def process_successful_submission
    consent = UserConsentSts.active.find_by(
      user:, target_issuer:, actor_issuer:,
    )
    if consent
      # Refresh the consent timestamp so a previously expired consent becomes valid again.
      consent.update!(created_at: Time.zone.now)
    else
      UserConsentSts.create!(user:, target_issuer:, actor_issuer:)
    end
  end
end
