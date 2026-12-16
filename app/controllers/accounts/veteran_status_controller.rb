# frozen_string_literal: true

module Accounts
  # Static confirmation and removal require authentication, but never profile PII or a
  # usable result. Retrieval belongs to VeteranStatusAuthorizationController's VA flow.
  class VeteranStatusController < ApplicationController
    prepend_before_action :render_not_found, unless: :veteran_status_enabled?
    before_action :confirm_two_factor_authenticated
    before_action :confirm_user_is_not_suspended
    before_action :confirm_password_change_not_required

    def show; end

    def destroy
      VeteranStatus::RevokeRetrieval.new(user: current_user).call
      analytics.veteran_status_retrieve_consent_revoked
      flash[:success] = t('account.veteran_status.flash.revoked')
      redirect_to account_url
    end

    private

    def veteran_status_enabled?
      IdentityConfig.store.va_lighthouse_verification_enabled
    end
  end
end
