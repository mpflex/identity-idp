# frozen_string_literal: true

module Accounts
  # Retrieves a verified user's veteran information through VA's consent flow (OAuth
  # authorization code grant). #create records consent to retrieve and sends the user to VA,
  # or to the mock VA page; VA returns them to #callback. Nothing about the user is sent to
  # VA, so the PII doesn't need to be unlocked.
  #
  # The pending request lives in the user session, bound to the user, and is used once. A
  # second start (for example in another tab) replaces the first, whose callback then fails
  # with state_mismatch.
  class VeteranStatusAuthorizationController < ApplicationController
    SESSION_KEY = :veteran_status_va_authorization
    AUTHORIZATION_TTL = 10.minutes.freeze

    prepend_before_action :render_not_found, unless: :enabled?
    before_action :redirect_unauthenticated_callback, only: :callback
    before_action :confirm_two_factor_authenticated
    before_action :confirm_user_is_not_suspended
    before_action :confirm_password_change_not_required
    before_action :confirm_verified
    before_action :confirm_not_rate_limited, only: :create

    def create
      unless params.dig(:veteran_status, :retrieve_consent) == '1'
        flash[:error] = t('account.veteran_status.flash.consent_required')
        return redirect_to account_url
      end

      oauth_client = VeteranStatus::VaClientFactory.oauth_client
      unless oauth_client.configured?
        flash[:error] = t('account.veteran_status.flash.error')
        return redirect_to account_url
      end

      consent = UserConsentVeteranStatus.grant_retrieve!(user: current_user)
      analytics.veteran_status_retrieve_consent_granted(refreshed: !consent.previously_new_record?)
      rate_limiter.increment!

      authorization_request = VeteranStatus::OauthAuthorizationRequest.generate
      store_authorization_request(authorization_request)
      analytics.veteran_status_va_authorization_started

      redirect_to oauth_client.authorization_url(authorization_request), allow_other_host: true
    end

    def callback
      authorization_request, expired = consume_authorization_request
      result = VeteranStatus::VerificationRetrieval.new(user: current_user, analytics:).call(
        authorization_request:,
        expired:,
        state: string_param(:state),
        code: string_param(:code),
        error: string_param(:error),
      )
      flash_type, message = result_flash(result)
      flash[flash_type] = message

      redirect_to account_url
    end

    private

    def enabled?
      IdentityConfig.store.va_lighthouse_verification_enabled
    end

    # A user whose session ended while at VA can't finish this request: its PKCE verifier was
    # in the old session. Send them to sign in without saving the callback URL, so the code
    # and state aren't kept in the new session or replayed after sign-in.
    def redirect_unauthenticated_callback
      return if user_signed_in?

      flash[:info] = t('account.veteran_status.flash.va_session_expired')
      redirect_to new_user_session_url
    end

    def confirm_verified
      return if current_user.active_profile.present?

      redirect_to current_user.password_reset_profile ? reactivate_account_url : account_url
    end

    def confirm_not_rate_limited
      return unless rate_limiter.limited?

      analytics.rate_limit_reached(limiter_type: :veteran_status_check)
      flash[:error] = t('account.veteran_status.flash.rate_limited')
      redirect_to account_url
    end

    def result_flash(result)
      case result.status
      when :retrieved
        [:success, helpers.veteran_status_requested_data_copy('flash.service_history_checked')]
      when :denied then [:info, t('account.veteran_status.flash.va_denied')]
      else [:error, t('account.veteran_status.flash.error')]
      end
    end

    def store_authorization_request(authorization_request)
      user_session[SESSION_KEY] = authorization_request.to_h.merge(
        'created_at' => Time.zone.now.to_i,
        'user_uuid' => current_user.uuid,
      )
    end

    # Removes the request from the session, so it can be used once.
    # @return [Array(VeteranStatus::OauthAuthorizationRequest, Boolean)] the request, or nil if
    #   missing, expired or another user's; and whether it had expired
    def consume_authorization_request
      data = user_session.delete(SESSION_KEY)
      return [nil, false] unless data.is_a?(Hash)

      data = data.with_indifferent_access
      return [nil, false] unless data[:user_uuid] == current_user.uuid

      created_at = data[:created_at]
      return [nil, false] unless created_at.is_a?(Integer)
      return [nil, true] if Time.zone.at(created_at) <= AUTHORIZATION_TTL.ago

      [VeteranStatus::OauthAuthorizationRequest.from_h(data), false]
    end

    def string_param(key)
      params[key] if params[key].is_a?(String)
    end

    def rate_limiter
      @rate_limiter ||= RateLimiter.new(user: current_user, rate_limit_type: :veteran_status_check)
    end
  end
end
