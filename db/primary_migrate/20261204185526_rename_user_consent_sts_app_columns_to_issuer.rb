# frozen_string_literal: true

class RenameUserConsentStsAppColumnsToIssuer < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      rename_column :user_consent_sts, :target_app, :target_issuer
      rename_column :user_consent_sts, :actor_app, :actor_issuer
    end
  end

  def down
    safety_assured do
      rename_column :user_consent_sts, :actor_issuer, :actor_app
      rename_column :user_consent_sts, :target_issuer, :target_app
    end
  end
end
