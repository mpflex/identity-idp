# frozen_string_literal: true

module NDS
  class OptOutController < ApplicationController
    def create
      previous_bucket = nds_layout? ? 'nds' : nil

      cookies.permanent[:nds_layout] = { value: 'opt_out', httponly: true }
      cookies.delete(:ui_test_bucket)

      analytics.nds_look_and_feel_opted_out(previous_bucket:)

      redirect_back(fallback_location: root_url, allow_other_host: false)
    end
  end
end
