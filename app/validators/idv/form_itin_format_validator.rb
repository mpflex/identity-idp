# frozen_string_literal: true

module Idv
  module FormItinFormatValidator
    extend ActiveSupport::Concern

    included do
      validates :itin, presence: true
      validates_format_of :itin,
                          with: /\A\d{3}-?\d{2}-?\d{4}\z/,
                          message: ->(_, _) { I18n.t('idv.errors.pattern_mismatch.itin') },
                          allow_blank: false
      validates_format_of :itin,
                          with: /\A9/,
                          message: ->(_, _) { I18n.t('idv.errors.pattern_mismatch.itin_start') },
                          allow_blank: false
    end
  end
end
