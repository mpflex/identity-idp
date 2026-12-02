# frozen_string_literal: true

class CreateUserConsentVeteranStatus < ActiveRecord::Migration[8.1]
  def change
    create_table :user_consent_veteran_status,
                 comment: 'Records of user consent to retrieve and share veteran status' do |t|
      t.references :user, null: false, foreign_key: true, comment: 'sensitive=false'
      t.string :consent_type, null: false, comment: 'Either retrieve or share sensitive=false'
      t.string :target_app,
               comment: 'Issuer of the SP the user consented to share with; ' \
                        'null for retrieve sensitive=false'
      t.boolean :is_revoked,
                null: false,
                default: false,
                comment: 'Whether the user revoked consent. ' \
                         'False means consent is currently active. sensitive=false'
      t.datetime :created_at, null: false, comment: 'sensitive=false'
      t.datetime :updated_at, null: false, comment: 'sensitive=false'

      t.index :user_id,
              unique: true,
              where: "consent_type = 'retrieve' AND NOT is_revoked",
              name: 'index_user_consent_veteran_status_on_active_retrieve'
      t.index [:user_id, :target_app],
              unique: true,
              where: "consent_type = 'share' AND NOT is_revoked",
              name: 'index_user_consent_veteran_status_on_active_share_target'
      t.check_constraint "(consent_type = 'retrieve' AND target_app IS NULL) OR " \
                         "(consent_type = 'share' AND target_app IS NOT NULL)",
                         name: 'user_consent_veteran_status_target_app_by_type'
    end
  end
end
