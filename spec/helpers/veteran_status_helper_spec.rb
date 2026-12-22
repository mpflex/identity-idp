require 'rails_helper'

RSpec.describe VeteranStatusHelper do
  describe '#veteran_status_requested_data_copy' do
    %i[en es fr zh].each do |locale|
      [false, true].each do |rating_enabled|
        context "in #{locale} with disability rating enabled=#{rating_enabled}" do
          before do
            allow(IdentityConfig.store).to receive(:va_lighthouse_disability_rating_enabled)
              .and_return(rating_enabled)
          end

          it 'only mentions disability rating when it is requested' do
            I18n.with_locale(locale) do
              rating_label = t('account.veteran_status.disability_rating.heading').downcase
              %w[intro retrieve_consent flash.service_history_checked].each do |key|
                copy = helper.veteran_status_requested_data_copy(key)
                suffix = '_with_disability_rating' if rating_enabled
                expect(copy).to eq(t("account.veteran_status.#{key}#{suffix}", app_name: APP_NAME))
                if rating_enabled
                  expect(copy.downcase).to include(rating_label)
                else
                  expect(copy.downcase).not_to include(rating_label)
                end
              end
            end
          end
        end
      end
    end
  end
end
