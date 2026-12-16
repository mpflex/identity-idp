# frozen_string_literal: true
class AddAssertedIalAcrToReturnLog < ActiveRecord::Migration[8.1]
  def change
    add_column :sp_return_logs, :asserted_ial_acr, :string, comment: 'sensitive=false'
    add_column :sp_return_logs, :asserted_aal_acr, :string, comment: 'sensitive=false'
    add_column :sp_return_logs, :profile_idv_level, :integer, comment: 'sensitive=false'
  end
end


