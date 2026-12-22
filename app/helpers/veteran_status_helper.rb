# frozen_string_literal: true

module VeteranStatusHelper
  # Only promise the datasets that this refresh requests. Revocation copy separately
  # covers all saved datasets, including ratings retained while the flag is disabled.
  def veteran_status_requested_data_copy(key)
    suffix = if IdentityConfig.store.va_lighthouse_disability_rating_enabled
               '_with_disability_rating'
             end
    t("account.veteran_status.#{key}#{suffix}", app_name: APP_NAME)
  end
end
