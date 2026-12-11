# frozen_string_literal: true

class CreateVeteranServiceHistoryResults < ActiveRecord::Migration[8.1]
  def change
    create_table :veteran_service_history_results,
                 comment: 'Latest VA service history snapshot per user' do |t|
      t.references :user,
                   null: false,
                   foreign_key: true,
                   index: { unique: true },
                   comment: 'sensitive=false'
      t.text :encrypted_result,
             null: false,
             comment: 'Encrypted normalized service history and outcome sensitive=true'
      t.string :source,
               null: false,
               comment: 'Source of the service history snapshot sensitive=false'
      t.datetime :checked_at,
                 null: false,
                 comment: 'When the service history was requested sensitive=false'
      t.timestamps comment: 'sensitive=false'
    end
  end
end
