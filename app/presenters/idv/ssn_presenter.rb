# frozen_string_literal: true

module Idv
  class SsnPresenter
    include ActionView::Helpers::TranslationHelper

    attr_reader :sp_name, :ssn_form, :itin_form, :step_indicator_steps, :active_tab

    def initialize(
      sp_name:,
      ssn_form:,
      step_indicator_steps:,
      itin_enabled: false,
      itin_form: Idv::ItinFormatForm.new(nil),
      active_tab: :ssn
    )
      @sp_name = sp_name
      @ssn_form = ssn_form
      @itin_form = itin_form
      @step_indicator_steps = step_indicator_steps
      @itin_enabled = itin_enabled
      @active_tab = active_tab
    end

    def exit_text
      if sp_name.present?
        t('doc_auth.info.exit.with_sp', app_name: APP_NAME, sp_name: sp_name)
      else
        t('doc_auth.info.exit.without_sp')
      end
    end

    def updating_ssn?
      ssn_form.updating_ssn?
    end

    def itin_enabled?
      @itin_enabled
    end
  end
end
