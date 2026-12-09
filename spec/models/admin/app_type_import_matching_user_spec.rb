# frozen_string_literal: true

# Verifies that a brand new app type can be imported for an admin with a matching user, where the import
# creates a dynamic model table referencing users. The import runs in before(:all), outside an example
# transaction, so its migrations use the threaded path as they do in production.
require 'rails_helper'

RSpec.describe Admin::AppTypeImport, type: :model, skip: 'Reproduces consected/restructure#1655 until it is fixed' do
  before :all do
    change_setting('AllowDynamicMigrations', true)
    Seeds.setup

    # Threaded migrations use their own connection, so the schema must be in the configured search path.
    # dynamic_test is in that path, as used by the migration_connection_spec probe tables.
    @schema_name = 'dynamic_test'

    @admin, = UserSupport.create_admin(nil, with_matching_user: true)
    @table_name = "matching_user_t#{SecureRandom.hex(4)}s"
    dynamic_model = {
      name: @table_name.humanize,
      table_name: @table_name,
      schema_name: @schema_name,
      primary_key_name: 'id',
      foreign_key_name: 'master_id',
      field_list: 'master_id',
      category: 'test',
      options: nil,
      updated_at: '2024-01-01T00:00:00Z'
    }
    config = {
      app_type: {
        name: "matching_user_t#{SecureRandom.hex(5)}",
        label: 'Matching user app',
        default_schema_name: @schema_name,
        associated_dynamic_models: [dynamic_model],
        valid_associated_activity_logs: []
      }
    }
    @app_type, @import_results = described_class.import_config(config, @admin, format: :raw)
  end

  after :all do
    migration_dir = Rails.root.join(Admin::MigrationGenerator.app_migrations_root, @schema_name)
    FileUtils.rm_f Dir.glob(migration_dir.join("*_create_#{@table_name}_*"))
    FileUtils.rm_f Dir.glob(Rails.root.join(Admin::MigrationConnection.db_migration_failed_dirname, "*_create_#{@table_name}_*"))
    ActiveRecord::Base.connection.execute("DROP TABLE IF EXISTS #{@schema_name}.#{@table_name}")
    change_setting('AllowDynamicMigrations', false)
  end

  it 'imports the new app type without an error' do
    expect(@import_results).not_to be_a(Exception)
    expect(@app_type).to be_persisted
  end

  it 'moves the matching user into the new app type' do
    expect(User.find_by(email: @admin.email).app_type_id).to eq(@app_type.id)
  end

  it 'creates the dynamic model table for the new app type' do
    connection = ActiveRecord::Base.connection
    table = connection.quote("#{@schema_name}.#{@table_name}")
    expect(connection.select_value("SELECT to_regclass(#{table}) IS NOT NULL")).to be(true)
  end
end
