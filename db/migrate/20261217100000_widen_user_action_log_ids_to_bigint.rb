# frozen_string_literal: true

class WidenUserActionLogIdsToBigint < ActiveRecord::Migration[8.0]
  def up
    change_column :user_action_logs, :index_action_ids, :bigint, array: true
    change_column :user_action_logs, :item_id, :bigint
  end

  def down
    change_column :user_action_logs, :index_action_ids, :integer, array: true
    change_column :user_action_logs, :item_id, :integer
  end
end
