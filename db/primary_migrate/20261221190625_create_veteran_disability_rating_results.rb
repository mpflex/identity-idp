# frozen_string_literal: true

class CreateVeteranDisabilityRatingResults < ActiveRecord::Migration[8.1]
  def change
    create_table :veteran_disability_rating_results,
                 comment: 'Latest VA combined disability rating snapshot per user' do |t|
      t.references :user,
                   null: false,
                   foreign_key: true,
                   index: { unique: true },
                   comment: 'sensitive=false'
      t.text :encrypted_result,
             null: false,
             comment: 'Encrypted normalized disability rating and outcome sensitive=true'
      t.string :source,
               null: false,
               comment: 'Source of the disability rating snapshot sensitive=false'
      t.datetime :checked_at,
                 null: false,
                 comment: 'When the disability rating was requested sensitive=false'
      t.timestamps comment: 'sensitive=false'
    end
  end
end
