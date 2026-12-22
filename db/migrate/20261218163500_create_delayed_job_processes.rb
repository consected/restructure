# frozen_string_literal: true

class CreateDelayedJobProcesses < ActiveRecord::Migration[8.0]
  def change
    create_table :delayed_job_processes do |t|
      t.string :worker_id, null: false
      t.string :hostname
      t.integer :pid
      t.string :queues, array: true, default: []
      t.datetime :started_at, null: false
      t.datetime :last_heartbeat_at, null: false
      t.timestamps
    end

    add_index :delayed_job_processes, :worker_id, unique: true
    add_index :delayed_job_processes, :last_heartbeat_at
  end
end
