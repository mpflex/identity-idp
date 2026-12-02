# frozen_string_literal: true

class CreateVeteranStatusResults < ActiveRecord::Migration[8.1]
  def change
    create_table :veteran_status_results,
                 comment: 'Latest veteran status check result per user' do |t|
      t.references :user,
                   null: false,
                   foreign_key: true,
                   index: { unique: true },
                   comment: 'sensitive=false'
      t.text :encrypted_result,
             null: false,
             comment: 'Encrypted JSON of veteran status and reason sensitive=true'
      t.string :source,
               null: false,
               comment: 'Source of the veteran status check sensitive=false'
      t.datetime :checked_at,
                 null: false,
                 comment: 'When the veteran status check ran sensitive=false'
      t.timestamps comment: 'sensitive=false'
    end
  end
end
