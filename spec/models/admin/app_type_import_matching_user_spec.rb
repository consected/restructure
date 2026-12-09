# frozen_string_literal: true

# Verifies imports for an admin with a matching user, including threaded migrations that reference users.
# Also verifies the matching user is restored after dry runs and failed imports. The main import runs in
# before(:all), outside an example transaction, so its migrations use the threaded path as in production.
require 'rails_helper'

RSpec.describe Admin::AppTypeImport, type: :model do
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
    # Remove the definition too, so later specs don't try to enable it without its table
    DynamicModel.where(schema_name: @schema_name, table_name: @table_name).find_each do |dm|
      ActiveRecord::Base.connection.execute("DELETE FROM dynamic_model_history WHERE dynamic_model_id = #{dm.id}")
      dm.delete
    end
    DynamicModel.routes_reload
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

  it 'restores the matching user app type after a dry run' do
    previous_app_type_id = import_base_app_type.id

    app_type, results = described_class.import_config(
      import_config('matching_user_dry_run'), @admin, format: :raw, dry_run: true
    )

    expect(app_type).to be_persisted
    expect(results).to be_a(Hash)
    expect(matching_user.app_type_id).to eq(previous_app_type_id)
    expect(@admin.matching_user_app_type&.id).to eq(previous_app_type_id)
  end

  it 'restores the matching user app type when a skip-fail import fails without setting an app type' do
    previous_app_type_id = import_base_app_type.id
    force_import_failure

    app_type, results = described_class.import_config(
      import_config('matching_user_skip_fail'), @admin, format: :raw, skip_fail: true
    )

    expect(app_type).to be_nil
    expect(results).to be_a(Hash)
    expect(matching_user.app_type_id).to eq(previous_app_type_id)
  end

  it 'restores the matching user app type when the import fails after the user is saved' do
    previous_app_type_id = import_base_app_type.id
    force_import_failure

    importer, error = described_class.import_config(
      import_config('matching_user_failed'), @admin, format: :raw, skip_fail: false
    )

    expect(importer).to be_a(described_class)
    expect(error.message).to eq('forced import failure')
    expect(matching_user.app_type_id).to eq(previous_app_type_id)
  end

  def matching_user
    User.find_by!(email: @admin.email)
  end

  # Fail the import after the matching user has been saved, before the import records its new app type id
  def force_import_failure
    allow_any_instance_of(described_class)
      .to receive(:force_report_short_names)
      .and_raise(StandardError, 'forced import failure')
  end

  # Import a second app type without dynamic models, so the matching user is moved to it
  # without running migrations. Restore examples then have a known previous app type.
  def import_base_app_type
    app_type, results = described_class.import_config(import_config('matching_user_base'), @admin, format: :raw)
    expect(results).not_to be_a(Exception)
    expect(app_type).to be_persisted
    expect(matching_user.app_type_id).to eq(app_type.id)
    app_type
  end

  def import_config(name)
    {
      app_type: {
        name: "#{name}_#{SecureRandom.hex(4)}",
        label: name.humanize,
        default_schema_name: @schema_name,
        associated_dynamic_models: [],
        valid_associated_activity_logs: []
      }
    }
  end
end
