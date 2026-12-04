# frozen_string_literal: true

module Accounts
  # Checks a verified user's veteran status with the VA after they consent to the retrieval.
  class VeteranStatusController < ApplicationController
    prepend_before_action :render_not_found, unless: :veteran_status_enabled?
    before_action :confirm_two_factor_authenticated
    before_action :handle_suspended_user
    before_action :confirm_password_change_not_required
    before_action :confirm_verified, only: :create
    before_action :confirm_not_rate_limited, only: :create
    before_action :confirm_pii_not_locked, only: :create
    before_action :confirm_pii_in_session, only: :create

    def create
      unless params.dig(:veteran_status, :retrieve_consent) == '1'
        flash[:error] = t('account.veteran_status.flash.consent_required')
        return redirect_to account_url
      end

      consent = UserConsentVeteranStatus.grant_retrieve!(user: current_user)
      analytics.veteran_status_retrieve_consent_granted(refreshed: !consent.previously_new_record?)

      rate_limiter.increment!
      result = VeteranStatus::Checker.new(user: current_user, pii:, analytics:).call
      set_result_flash(result)

      redirect_to account_url
    end

    def show; end

    def destroy
      VeteranStatus::RevokeRetrieval.new(user: current_user).call
      analytics.veteran_status_retrieve_consent_revoked
      flash[:success] = t('account.veteran_status.flash.revoked')
      redirect_to account_url
    end

    def unlock
      user_session[:stored_location] = account_url
      if pii_locked_for_session?(current_user)
        user_session[:context] = 'reauthentication'
        redirect_to login_two_factor_options_path
      else
        redirect_to capture_password_url
      end
    end

    private

    def veteran_status_enabled?
      IdentityConfig.store.va_lighthouse_confirmation_enabled
    end

    def confirm_verified
      return if current_user.active_profile.present?

      redirect_to current_user.password_reset_profile ? reactivate_account_url : account_url
    end

    def confirm_pii_not_locked
      return unless pii_locked_for_session?(current_user)

      user_session[:stored_location] = account_url
      user_session[:context] = 'reauthentication'
      redirect_to login_two_factor_options_path
    end

    def confirm_pii_in_session
      return if pii.present?

      user_session[:stored_location] = account_url
      redirect_to capture_password_url
    end

    def confirm_not_rate_limited
      return unless rate_limiter.limited?

      analytics.rate_limit_reached(limiter_type: :veteran_status_check)
      flash[:error] = t('account.veteran_status.flash.rate_limited')
      redirect_to account_url
    end

    # A :consent_required result means consent was revoked during the VA request, since
    # #create grants consent first, so it gets the generic error message.
    def set_result_flash(result)
      if result.error.present? || result.confirmation_result&.status == :error
        flash[:error] = t('account.veteran_status.flash.error')
      else
        flash[:success] = t('account.veteran_status.flash.checked')
      end
    end

    def pii
      return @pii if defined?(@pii)

      @pii = Pii::Cacher.new(current_user, user_session).fetch(current_user.active_profile.id)
    end

    def rate_limiter
      @rate_limiter ||= RateLimiter.new(user: current_user, rate_limit_type: :veteran_status_check)
    end
  end
end
