# frozen_string_literal: true

require 'tmpdir'
require "#{Rails.root}/spec/support/user_support"
require "#{Rails.root}/spec/support/seeds"
require './db/table_generators/external_identifiers_table'

$STARTED_AT = DateTime.now.to_i

module SetupHelper
  SpecTallyTable = 'rails_spec_db_tally'
  DefaultMigrationsDir = 'db/migrations'
  LAZY_APP_SCHEMAS = %w[biodata play_ipa sample_tracking study_info study_rec].freeze

  # Tally table rows that record suspended app definitions, as well as completed global setups
  class AppDefinitionTally < ActiveRecord::Base
    self.table_name = 'ml_app.rails_spec_db_tally'
    self.primary_key = nil
  end

  # The definition classes whose records are suspended and resumed for lazy app schemas
  # @return [Array<Class>] ExternalIdentifier, DynamicModel and ActivityLog
  def self.app_definition_classes
    [ExternalIdentifier, DynamicModel, ActivityLog]
  end

  # Disable the active external identifiers, dynamic models and activity logs in the given lazy app schemas.
  #
  # Each suspended definition is recorded in the tally table as +suspended_app_definition/<class>/<id>+,
  # so {resume_app_definitions} can find and restore it.
  #
  # @param [Array<String>] schemas lazy app schema names from {LAZY_APP_SCHEMAS}; all of them if none are given
  # @raise [ArgumentError] if any schema is not in {LAZY_APP_SCHEMAS}
  # @return [void]
  def self.suspend_app_definitions(*schemas)
    schemas = LAZY_APP_SCHEMAS if schemas.empty?
    raise ArgumentError, 'Not a lazy app schema' unless (schemas - LAZY_APP_SCHEMAS).empty?

    changed = false
    ActiveRecord::Base.transaction do
      app_definition_classes.each do |klass|
        definitions = klass.active.where(schema_name: schemas)
        ids = definitions.pluck(:id)
        next if ids.empty?

        names = ids.map { |id| "suspended_app_definition/#{klass.name}/#{id}" }
        # Only add tally rows for definitions not already suspended, so repeated suspends do not duplicate them
        existing_names = AppDefinitionTally.where(name: names).pluck(:name)
        rows = (names - existing_names).map { |name| { name:, updated_at: Time.current } }
        AppDefinitionTally.insert_all!(rows) if rows.any?
        definitions.where(id: ids).update_all(disabled: true, updated_at: Time.current)
        # Drop cached definitions so the disabled state is picked up
        ids.each { |id| klass.definition_cache.delete(id) }
        changed = true
      end
    end
    refresh_app_definitions if changed
  end

  # Re-enable the definitions suspended by {suspend_app_definitions} for the given lazy app schemas,
  # regenerate their models and remove their tally rows.
  #
  # @param [Array<String>] schemas lazy app schema names from {LAZY_APP_SCHEMAS}; at least one is required
  # @raise [ArgumentError] if no schemas are given, or any schema is not in {LAZY_APP_SCHEMAS}
  # @return [void]
  def self.resume_app_definitions(*schemas)
    raise ArgumentError, 'Not a lazy app schema' unless schemas.any? && (schemas - LAZY_APP_SCHEMAS).empty?

    resumed = []
    ActiveRecord::Base.transaction do
      app_definition_classes.each do |klass|
        prefix = "suspended_app_definition/#{klass.name}/"
        names = AppDefinitionTally.where('name LIKE ?', "#{prefix}%").pluck(:name)
        # The definition id is the suffix of the tally name
        ids = names.map { |name| Integer(name.delete_prefix(prefix)) }
        definitions = klass.where(schema_name: schemas, id: ids)
        restored = definitions.to_a
        resumed.concat(restored)
        definitions.update_all(disabled: false, updated_at: Time.current) if definitions.exists?
        restored.each { |definition| klass.definition_cache.delete(definition.id) }
        restored_names = restored.map { |definition| "#{prefix}#{definition.id}" }
        AppDefinitionTally.where(name: restored_names).delete_all
      end
    end
    # Models are only regenerated when something was resumed
    return if resumed.empty?

    app_definition_classes.each(&:reset_active_model_configurations!)
    resumed.each do |definition|
      definition.reload.generate_model
      definition.add_master_association
    end
    refresh_app_definitions
  end

  # Reset the active model configurations of all app definition classes, reload the configs and clear the Rails cache.
  # @return [void]
  def self.refresh_app_definitions
    app_definition_classes.each(&:reset_active_model_configurations!)
    reload_configs
    Rails.cache.clear
  end

  # Check that instance variables do not hold objects whose class has since been reloaded.
  #
  # Reloaded classes leave stale objects behind, which fail in hard-to-trace ways. Values that
  # are nil, unnamed, a CollectionProxy or not a constant class name are skipped. The check
  # returns as soon as it finds a variable whose class is current, so later variables are not checked.
  #
  # @param [Array<Symbol>] instance_variables names of the instance variables to check,
  #   usually from +instance_variables+
  # @param [Object] context the object that holds the instance variables, such as the example
  # @raise [FphsException] if a variable's class has been reloaded or its constant removed
  # @return [void]
  def self.raise_if_stale_instance_variables!(instance_variables, context)
    instance_variables.each do |var|
      # Check if the variable's class has been reloaded since it was assigned
      var_val = context.instance_variable_get(var)
      var_class = var_val.class
      next if var_class&.name.nil? # Typically if an instance variable is holding a Class object itself
      # CollectionProxy is just a wrapper, skip it
      next if var_class.name == 'ActiveRecord::Associations::CollectionProxy'
      next unless var_class.name =~ /^[A-Z]/ # Skip non-constant class names (e.g., "scantrons")

      # A removed constant means the class was reloaded without it, so the object is stale too
      current_class = begin
        var_class.name.constantize
      rescue NameError
        nil
      end
      next if var_class == current_class

      raise FphsException, "Class of instance variable #{var} (#{var_class.name}) has been reloaded in #{self}. Please reassign it within the test to avoid stale class issues."
    end
  end

  # The admin used for automated changes made during setup. Created once and memoized.
  # @return [Admin]
  def self.auto_admin
    @auto_admin ||= ::UserSupport.create_admin('auto-admin').first
  end

  # The admin used for registration. Recreated if the memoized record no longer exists.
  # @return [Admin]
  def self.registration_admin
    @registration_admin = nil if @registration_admin && !Admin.exists?(id: @registration_admin.id)
    @registration_admin ||= ::UserSupport.create_admin('registration').first
  end

  # The name of the database the spec suite is connected to
  # @return [String]
  def self.db_name
    ActiveRecord::Base.connection.current_database
  end

  # Remove all pending delayed jobs, so none run during the tests
  # @return [void]
  def self.clear_delayed_job
    put_now 'Clear delayed_job'

    ActiveRecord::Base.connection.execute 'truncate delayed_jobs;'
  end

  # Ensure the template user (+Settings::TemplateUserEmail+) exists, seeding it from +db/seeds.rb+ if it does not.
  # @return [void]
  def self.setup_template_user
    put_now 'Setup template user'
    # Do some setup that could impact all tests through the availability of master associations
    tue = Settings::TemplateUserEmail&.downcase
    require "#{Rails.root}/db/seeds.rb" unless User.active.find_by(email: tue)
    tu = User.find_by(email: tue)
    return if tu

    put_now 'Setup template user'
    Seeds::BUsers.setup
    Rails.cache.clear
  end

  # Create the app types, external identifiers, activity logs and test dynamic models used by the specs.
  #
  # Skipped if the +app_setup+ tally entry is present. Records that entry when complete.
  #
  # @raise [FphsException] if the +bhs_assignments+ resource is not set up
  # @return [void]
  def self.full_app_setup
    return if spec_tally_done?('app_setup')

    SetupHelper.check_bhs_assignments_table

    put_now 'Setup apps'
    sql = "SELECT pg_catalog.setval('ml_app.app_types_id_seq', (select max(id)+1 from ml_app.app_types), true);"
    ActiveRecord::Base.connection.execute sql
    put_now 'Setup ActivityLogPlayerContactPhone'
    SetupHelper.setup_al_player_contact_phones
    %i[email embed_test].each do |process_name|
      SetupHelper.setup_al_player_contact(process_name)
    end
    put_now 'Setup ext_identifier'
    SetupHelper.setup_ext_identifier
    put_now 'setup_test_app'
    SetupHelper.setup_test_app
    SetupHelper.check_bhs_assignments_table true

    raise FphsException, 'bhs_assignment not set up' unless Resources::Models.find_by resource_name: 'bhs_assignments'

    put_now 'setup_ref_data_app'
    SetupHelper.setup_ref_data_app

    put_now 'Handle zeus_bulk_message'
    # Disable enabled zeus_bulk_message activity logs so they do not interfere with the tests
    als = ActivityLog.active.where(item_type: 'zeus_bulk_message')
    als.each do |a|
      a.update! current_admin: a.admin, disabled: true if a.enabled?
    end

    # Create DMs that should never be edited
    %w[test_created_by_recs test_dm_spec_created_by_recs].each do |table_name|
      DynamicModelSupport.generate_test_dynamic_model table_name: table_name
    end

    # Create DMs that can be updated during tests (uses an alt option to generate the full name)
    # test_<alt-option>_recs
    %w[orig_opt dialog_before comments config_triggers].each do |alt_option|
      table_name = "test_#{alt_option}_recs"
      DynamicModelSupport.generate_test_dynamic_model table_name: table_name, allow_updating: true
    end

    SetupHelper.add_to_spec_db('app_setup')
  end

  # Delete leftover test migration files from the app migrations directory, including rolled back migrations.
  # Only test-named files are removed from the per-schema test folders.
  # @return [void]
  def self.clean_app_migrations_dirs
    put_now 'Clean app migrations dirs'
    app_migrations_root = Rails.root.join(Admin::MigrationGenerator.app_migrations_root)
    FileUtils.mkdir_p app_migrations_root
    clean_rolled_back_migrations_dir
    FileUtils.rm_f Dir.glob(File.join(app_migrations_root, 'redcap_test', '*test_*.rb'))
    FileUtils.rm_f Dir.glob(File.join(app_migrations_root, 'imports_test', '*test_imports*.rb'))
    FileUtils.rm_f Dir.glob(File.join(app_migrations_root, 'dynamic_test', '*.rb'))
    FileUtils.rm_f Dir.glob(File.join(app_migrations_root, 'test', '*test_*.rb'))
  end

  # The directory where rolled back app migration files are kept
  # @return [Pathname]
  def self.rolled_back_migrations_dirname
    Rails.root.join(Admin::MigrationGenerator.app_migrations_root, 'rolled_back')
  end

  # Move rolled back migration files into {rolled_back_migrations_dirname}.
  #
  # Files that do not exist are skipped. A failed move is logged as a warning rather than raised.
  #
  # @param [Array<String>] files paths of the migration files to move
  # @return [void]
  def self.move_rolled_back_migration_files(files)
    FileUtils.mkdir_p rolled_back_migrations_dirname
    files.each do |file|
      next unless File.exist?(file)

      FileUtils.mv file, rolled_back_migrations_dirname, force: true
    rescue SystemCallError => e
      Rails.logger.warn "Failed to move rolled-back migration '#{file}': #{e.message}"
    end
  end

  # Delete all migration files in {rolled_back_migrations_dirname}
  # @return [void]
  def self.clean_rolled_back_migrations_dir
    Dir.glob(File.join(rolled_back_migrations_dirname, '*.rb')).each do |file|
      FileUtils.rm_f file
    end
  end

  # Set up, then clear the temporary and compiled output of the Handlebars precompiler
  # @return [void]
  def self.clean_handlebars_dirs
    put_now 'Clean Handlebars precompiled dirs'
    HandlebarsPrecompiler.setup_directories
    HandlebarsPrecompiler.cleanup_tmp_dir
    HandlebarsPrecompiler.cleanup_compiled_output
  end

  # Remove any leftover app migration files for specified schema(s) to avoid conflicts
  # when the config is re-imported. This deletes the schema directories under the app migrations root.
  #
  # @param [Array<String>] schema_names schema names whose app migration directories are deleted
  # @return [void]
  def self.cleanup_migrations(*schema_names)
    puts "Cleaning up migrations for schemas: #{schema_names.join(', ')}"
    schema_names.each do |schema_name|
      puts "Cleaning up migrations for schema: #{schema_name}"
      db_migration_dirname = Rails.root.join(Admin::MigrationGenerator.app_migrations_root, schema_name)
      FileUtils.rm_rf(db_migration_dirname)
    end
  end

  # Prepare the test database for the spec suite and run the spec migrations.
  #
  # Drops and recreates the +redcap_test+ and +dynamic_test+ schemas, which destroys any data in them.
  # Removes the listed +schema_migrations+ versions so they run again, then migrates from +spec/migrations+.
  #
  # @return [void]
  def self.run_test_migrations
    # Checks for pending migrations before tests are run.
    # If you are not using ActiveRecord, you can remove this line.
    put_now 'Enforce migrations'
    # ActiveRecord::Migration.maintain_test_schema!

    SetupHelper.check_bhs_assignments_table

    sql = <<~END_SQL
      DROP SCHEMA IF EXISTS redcap_test CASCADE;
      CREATE SCHEMA redcap_test;
      DROP SCHEMA IF EXISTS dynamic_test CASCADE;
      CREATE SCHEMA dynamic_test;

      -- Clean up the migrations that need to be rerun in redcap-test
      delete from schema_migrations where version in (
        '20211105105700',
        '20211105105701',
        '20211105105702',
        '20210215184600',
        '20210215184601',
        '20210305184601',
        '20211101051705'
      );
    END_SQL

    ActiveRecord::Base.connection.execute sql

    SetupHelper.check_bhs_assignments_table
    # We need to ensure that dynamic tables are in place before we setup dynamic models
    # in each example, otherwise the tests lock up.
    db_migration_dirname = Rails.root.join('spec/migrations')
    Admin::MigrationGenerator.migration_context(db_migration_dirname).migrate
    SetupHelper.check_bhs_assignments_table
  end

  # Check whether the +bhs_assignments+ table exists, clearing the schema cache first.
  # @param [Boolean, nil] fail raise an error if the table is missing
  # @raise [RuntimeError] if +fail+ is truthy and the table is missing
  # @return [Boolean] whether the table exists
  def self.check_bhs_assignments_table(fail = nil)
    ActiveRecord::Base.connection.schema_cache.clear!
    res = ActiveRecord::Base.connection.table_exists?('bhs_assignments')
    put_now "******* bhs_assignments table exists in #{db_name}? #{res}" unless res
    raise 'bhs_assignments not present' if fail && !res

    res
  end

  # Set up the full test database: validate it, run the default migrations, set up the app DBs and seed it.
  #
  # Records the +db_setup+ tally entry when complete.
  #
  # @raise [RuntimeError] if the +bhs_assignments+ table is missing, or Scantron is not defined after seeding
  # @return [void]
  def self.setup_full_test_db
    put_now 'Validate and setup app dbs'
    SetupHelper.validate_db_setup
    SetupHelper.migrate_if_needed

    # The DB setup can be forced to skip with an env variable
    # It will automatically skip if a specific table is already in place
    SetupHelper.setup_app_dbs
    check_bhs_assignments_table true

    # Seed the database before loading files, since things like Scantron model and
    # controller will not exist without the seed
    put_now 'Seed setup'
    require "#{::Rails.root}/db/seeds.rb"
    # Seeds.setup is automatically run when seeds.rb is required
    $dont_seed = true
    raise 'Scantron not defined by seeds' unless defined?(Scantron) && defined?(ScantronsController)

    check_bhs_assignments_table true

    add_to_spec_db('db_setup')
  end

  # Create the SQL-defined tables, functions and triggers for the app DBs: eSign, BHS, adders and bulk messaging.
  #
  # Each group runs only when its marker table is missing, so existing setups are left in place.
  #
  # @return [void]
  def self.setup_app_dbs
    puts 'Setup app DBs'

    ActiveRecord::Base.connection.schema_cache.clear!

    unless ActiveRecord::Base.connection.table_exists?('activity_log_player_info_e_signs')
      puts 'ESign setup'
      # Setup the triggers, functions, etc
      sql_files = %w[create_al_table.sql create_ipa_inex_checklist_table.sql]
      sql_source_dir = Rails.root.join('spec', 'fixtures', 'app_configs', 'test_esign_sql')
      SetupHelper.setup_app_db sql_source_dir, sql_files
    end

    unless ActiveRecord::Base.connection.table_exists?('bhs_assignments')
      puts 'BHS setup'
      # ExportApp
      sql_files = %w[1-create_bhs_assignments_external_identifier.sql 2-create_activity_log.sql
                     3-add_notification_triggers.sql 4-add_testmybrain_trigger.sql 5-create_sync_subject_data_aws_db.sql
                     6-grant_roles_access_to_ml_app.sql]
      sql_source_dir = Rails.root.join('spec', 'fixtures', 'app_configs', 'bhs_sql')
      SetupHelper.setup_app_db sql_source_dir, sql_files

      SetupHelper.check_bhs_assignments_table true
    end

    unless ActiveRecord::Base.connection.table_exists?('adders')
      puts 'Adders setup'
      # Export App
      sql_files = %w[1-create_bhs_assignments_external_identifier.sql 2-create_activity_log.sql
                     6-grant_roles_access_to_ml_app.sql create_adders_table.sql]
      sql_source_dir = Rails.root.join('spec', 'fixtures', 'app_configs', 'config_tests_sql')
      SetupHelper.setup_app_db sql_source_dir, sql_files
    end

    unless ActiveRecord::Base.connection.table_exists?('zeus_bulk_message_statuses') &&
           ActiveRecord::Base.connection.table_exists?('zeus_short_links') &&
           ActiveRecord::Base.connection.table_exists?('zeus_short_link_clicks') &&
           ActiveRecord::Base.connection.table_exists?('zeus_bulk_message_recipients') &&
           ActiveRecord::Base.connection.table_exists?('player_contact_phone_infos')
      # Bulk
      # Setup the triggers, functions, etc
      sql_files = %w[test/drop_schema.sql test/create_schema.sql
                     bulk/create_zeus_bulk_messages_table.sql bulk/create_zeus_bulk_message_recipients_table.sql
                     bulk/dup_check_recipients.sql bulk/create_al_bulk_messages.sql
                     bulk/create_zeus_bulk_message_statuses.sql bulk/setup_master.sql bulk/create_zeus_short_links.sql
                     bulk/create_player_contact_phone_infos.sql
                     bulk/create_zeus_short_link_clicks.sql 0-scripts/z_grant_roles.sql]
      sql_source_dir = Rails.root.join('spec', 'fixtures', 'app_configs', 'bulk_msg_sql')
      SetupHelper.setup_app_db sql_source_dir, sql_files
    end

    ActiveRecord::Base.connection.schema_cache.clear!
  end

  # Check the test database is usable: a +.pgpass+ entry exists for it, and the +fphsetl+ role is present.
  #
  # @raise [RuntimeError] if the +.pgpass+ entry or the +fphsetl+ role is missing
  # @raise [Errno::ENOENT] if +~/.pgpass+ does not exist
  # @return [void]
  def self.validate_db_setup
    puts 'DB validation'

    # Ensure we are set up for this test
    pgpass = File.read("#{ENV.fetch('HOME', nil)}/.pgpass")
    res = pgpass.include?(db_name) || pgpass.include?('localhost:5432:*')
    raise ".pgpass does not contain entry for database #{db_name}" unless res

    q = ActiveRecord::Base.connection.execute "select * from pg_catalog.pg_roles where rolname='fphsetl'"
    res = q.ntuples
    raise "Database #{db_name} does not have role fphsetl set up" unless res == 1
  end

  # Run a single checked-in app migration without loading duplicate migration names from other app folders.
  #
  # The migration is copied to a temporary directory on its own, so only that file is run.
  #
  # @param [String] schema_name app migration directory under db/app_migrations
  # @param [Integer] version migration version to run
  # @raise [RuntimeError] if no migration with that version is found for the schema
  # @return [void]
  def self.run_app_migration(schema_name, version)
    migration_file = Rails.root.glob("db/app_migrations/#{schema_name}/#{version}_*.rb").first
    raise "App migration #{version} was not found for #{schema_name}" unless migration_file

    connection = ActiveRecord::Base.connection
    original_search_path = connection.schema_search_path
    begin
      # The migration DSL validates its target schema against the connection search path.
      connection.schema_search_path = (Admin::MigrationGenerator.current_search_paths + [schema_name, 'public']).uniq.join(',')
      temporary_root = Rails.root.join('tmp/agent-tmp')
      FileUtils.mkdir_p temporary_root
      # Copy only the requested file, so the migration context does not load other migrations
      Dir.mktmpdir('app_migration_', temporary_root) do |migration_dir|
        FileUtils.cp(migration_file, migration_dir)
        migration_context = Admin::MigrationGenerator.migration_context(migration_dir)
        # Test database templates can retain the version after omitting the app table itself.
        migration_table = connection.quote_table_name(migration_context.schema_migration.table_name)
        connection.delete(
          "DELETE FROM #{migration_table} WHERE version = #{connection.quote(version.to_s)}"
        )
        migration_context.migrate
      end
    ensure
      connection.schema_search_path = original_search_path
      Admin::MigrationGenerator.tables_and_views_reset!
    end
  end

  # Run the default migrations in +db/migrations+ against the current database.
  # @return [void]
  def self.migrate_if_needed
    puts 'Check migrations'

    # Outside the current transaction
    Admin::MigrationGenerator.migrate(DefaultMigrationsDir)
  end

  # Reload the app type configs, then the dynamic model, activity log and external identifier definitions and routes.
  # @return [void]
  def self.reload_configs
    put_now 'Reload configs'
    Rails.logger.info 'Reload configs'
    Admin::AppType.reset_memo_associated_items!
    AppControl.define_models
    ExternalIdentifier.enable_active_configurations
    DynamicModel.enable_active_configurations disable_on_failure: true
    ItemFlag.enable_active_configurations
    ActivityLog.enable_active_configurations
    DynamicModel.routes_reload
  end

  # Check that no more than one active activity log exists for +bhs_assignment+.
  # @raise [RuntimeError] if more than one +bhs_assignment+ activity log is found
  # @return [void]
  def self.check_activity_logs
    res = ActivityLog.conflicting_definitions('bhs_assignment', nil, nil)
    # puts res.pluck(:id, :name, :item_type, :rec_type, :process_name)
    raise 'multiple bhs_assignment activity logs already exist' if res.length > 1
  end

  # Disable duplicate active activity logs that share an item_type, rec_type and process_name.
  #
  # The first matching log in each group is kept, and the others are disabled.
  #
  # @return [void]
  def self.clean_conflicting_activity_logs
    sets = ActivityLog.active.select(:item_type, :rec_type, :process_name).distinct.reorder('').pluck(:item_type, :rec_type, :process_name)
    sets.each do |s|
      res = ActivityLog.conflicting_definitions(*s)
      next if res.length <= 1

      id = res.first.id
      clean = res.where.not(id:)
      puts "cleaning conflicting activity logs: #{clean.pluck(:id, :name, :item_type, :rec_type, :process_name)}"
      clean.update_all(disabled: true)
    end
  end

  # Seed the database for feature (system) specs. The options argument is not currently used.
  # @param [Hash] _options unused
  # @return [void]
  def self.feature_setup(_options = {})
    Rails.logger.info 'Feature setup'
    Seeds.setup
    # MasterDataSupport.create_data_set_outside_tx options
  end

  # Create the player contact activity log table for a process in the +dynamic_test+ schema, if it does not exist.
  #
  # For example, +:email+ gives the table +activity_log_player_contact_emails+.
  #
  # @param [Symbol, String] process_name process name, such as +:email+ or +:embed_test+
  # @return [void]
  def self.setup_al_player_contact(process_name)
    suffix = process_name.to_s.pluralize
    msg = "Setting up al player contact #{suffix}"
    Rails.logger.info msg
    put_now msg

    ActiveRecord::Base.connection.schema_cache.clear!

    table_name = "activity_log_player_contact_#{suffix}"
    return if ActivityLog.connection.table_exists? table_name

    TableGenerators.activity_logs_table(table_name, 'player_contacts', true,
                                        'data', 'select_email_direction', 'select_who',
                                        'emailed_when', 'select_result', 'select_next_step', 'follow_up_when',
                                        'protocol_id', 'notes', 'set_related_player_contact_rank',
                                        schema_name: 'dynamic_test')
    Rails.cache.clear
  end

  # Set up the Activity Log Player Contact Phones definition: seed its general selections and definition,
  # reload configs and update its tracker events.
  #
  # @raise [RuntimeError] if +ActivityLog::PlayerContactPhone+ is not defined after setup
  # @return [void]
  def self.setup_al_player_contact_phones
    Rails.logger.info 'Setting up al player contact phones'
    # Ensure that we seed the database, otherwise the PlayerContactPhonesController class does not exist

    Seeds::GeneralSelections.setup
    Seeds::ActivityLogPlayerContactPhone.setup

    reload_configs

    unless defined? ActivityLog::PlayerContactPhone
      raise 'Activity Log for Player Contact Phones has not been setup correctly.'
    end

    ActivityLog::PlayerContactPhone.definition.update_tracker_events
  end

  # Set up a general test Activity Log, using the template of an Activity Log Player Contact Phones but named
  # uniquely and attached to the chosen item_type and rec_type. Creates the table and definition if they are missing,
  # and regenerates the model if needed.
  #
  # @param [String] name unique name for the activity log
  # @param [Symbol, String] process_name process name for the activity log
  # @param [Symbol, String] item_type item type the activity log is attached to
  # @param [Symbol, String, nil] rec_type optional record type
  # @raise [RuntimeError] if the activity log cannot be set up, with the original error and backtrace in the message
  # @return [Class] the generated +ActivityLog::...+ class
  def self.setup_al_gen_tests(name, process_name, item_type, rec_type: nil)
    Seeds::GeneralSelections.setup if item_type&.to_s == 'player_contact'

    itn = ActivityLog.item_type_name(item_type, process_name, rec_type)
    tname = 'activity_log_' + itn.pluralize
    cname = 'ActivityLog::' + itn.ns_camelize

    ActiveRecord::Base.connection.schema_cache.clear!
    unless ActivityLog.connection.table_exists? tname
      TableGenerators.activity_logs_table(
        tname,
        item_type.to_s.pluralize,
        true,
        'data',
        'select_call_direction',
        'select_who',
        'called_when',
        'select_result',
        'select_next_step',
        'follow_up_when',
        'notes',
        'protocol_id',
        'set_related_player_contact_rank',
        'tag_select_allowed',
        'select_record_id_from_player_contacts',
        'tag_select_record_id_from_player_contacts',
        'result_json',
        'created_by_user_id'
      )
    end

    res = ActivityLog.unscoped.find_or_initialize_by(
      name:, item_type:,
      rec_type:,
      process_name:,
      action_when_attribute: 'called_when',
      field_list: 'data, select_call_direction, select_who, called_when, select_result, select_next_step,' \
                  'follow_up_when, notes, protocol_id, set_related_player_contact_rank',
      blank_log_field_list: 'select_who, called_when, select_next_step, follow_up_when, notes, protocol_id'
    )
    # Re-enable if previously disabled so the same DB record (and id) is reused,
    # preventing the definition_cache from pointing to a stale entry with a different id
    res.disabled = false if res.disabled?
    # Clean up other activity logs that conflict with this item_type, rec_type and process_name
    cleaned = ActivityLogSupport.cleanup_matching_activity_logs(item_type, rec_type, process_name, admin: auto_admin, excluding_id: res&.id)

    was_active = res.active_model_configuration?
    unless was_active
      # If this was a new item, set an admin. Also set disabled nil, since this forces regeneration of the model
      res.update!(current_admin: auto_admin, updated_at: DateTime.now, disabled: false)

      app_type = Admin::AppType.active.first
      # Ensure there is at least one user access control, otherwise we won't re-enable the process on future loads
      res.other_regenerate_actions
      res.add_user_access_controls(force: true, app_type:)
      res.update_tracker_events
      reload_configs
    end

    # Check implementation
    test = ActivityLog.active.where(name:).count == 1
    raise "Failed setup of activity log #{name}" unless test

    begin
      res.implementation_class
    rescue StandardError
      res.generate_model
      res.implementation_class
    end
    cname.constantize
  rescue StandardError, FphsException => e
    raise "Failed to setup gen test (#{name}, #{process_name}, #{item_type}, #{rec_type}) " \
          "=> #{res} - was_active: #{was_active} - cleaned: #{cleaned&.map(&:id)} - #{e}\n#{e.backtrace.join("\n")}"
  end

  # Create a test external identifier table, and remember its table and attribute names in instance variables.
  #
  # Existing tables are left in place. Table and attribute names default from +name+.
  #
  # @param [String] name identifier name, used in the default table and attribute names
  # @param [String, nil] implementation_table_name table name, defaulting to +test_external_<name>_identifiers+
  # @param [String, nil] implementation_attr_name attribute name, defaulting to +test_<name>_id+
  # @param [Object, nil] created_by passed to +TableGenerators.external_identifiers_table+
  # @param [Object, nil] assign_access passed to +TableGenerators.external_identifiers_table+
  # @param [Object, nil] add_disabled passed to +TableGenerators.external_identifiers_table+
  # @return [void]
  def self.setup_ext_identifier(name = 'test7', implementation_table_name: nil, implementation_attr_name: nil, created_by: nil, assign_access: nil, add_disabled: nil)
    Rails.logger.info "Setting up external identifier #{name}"
    @implementation_table_name = implementation_table_name || "test_external_#{name}_identifiers"
    @implementation_attr_name = implementation_attr_name || "test_#{name}_id"

    TableGenerators.external_identifiers_table(@implementation_table_name, true, @implementation_attr_name, created_by, assign_access, add_disabled, skip_if_exists: true)
  end

  # Import a new test BHS-style app type from the +bhs_app_type_test_config.json+ fixture.
  #
  # Existing Brain Health Study app types are disabled first, and the external identifier and limited access
  # controls on the new app type are disabled.
  #
  # @return [Admin::AppType] the newly imported app type
  def self.setup_test_app
    MasterSupport.disable_existing_records(nil, external_id_attribute: 'bhs_id')
    ata = Admin::AppType.active
    admin = Admin.active.first
    # Retire existing Brain Health Study app types so the test app is the only one with that label
    ata.where(label: 'Brain Health Study').or(ata.where(name: 'bhs')).each { |a| a.update!(disabled: true, label: 'BHS OLD', name: "bhs-old-#{a.id}", current_admin: admin) }
    reload_configs

    check_activity_logs
    app_name = "bhs_model_#{rand(100_000_000)}"

    config_dir = Rails.root.join('spec', 'fixtures', 'app_configs', 'config_files')
    config_fn = 'bhs_app_type_test_config.json'
    SetupHelper.setup_app_from_import app_name, config_dir, config_fn

    sa = ExternalIdentifier.active.find_by(name: 'bhs_assignments')
    if sa
      unless defined? BhsAssignment
        log 'Reloading external identifiers since BhsAssignment is not defined'
        ExternalIdentifier.define_models
        sa.update!(disabled: false, updated_at: DateTime.now, current_admin: auto_admin)
      end
    else
      s = ExternalIdentifier.find_by(name: 'bhs_assignments')
      raise 'BhsAssignment not found' unless s

      s.update!(current_admin: auto_admin, disabled: false) if s.disabled?
    end

    new_app_type = Admin::AppType.where(name: app_name).active.first
    # Disable external ID and limited access controls on the new app type
    Admin::UserAccessControl.active.where(
      app_type_id: new_app_type.id,
      resource_type: %i[external_id_assignments limited_access]
    ).each do |uac|
      uac.update(disabled: true, current_admin: Admin.active.first)
    end

    ExternalIdentifier.define_models
    new_app_type
  end

  # Import the ref-data test app from its fixture config, then create its NFS directories.
  # @return [Admin::AppType, nil] the ref-data app type, or nil if it was not imported
  def self.setup_ref_data_app
    app_name = 'ref-data'

    config_dir = Rails.root.join('spec', 'fixtures', 'app_configs', 'config_files')
    config_fn = 'ref-data_config.yaml'
    SetupHelper.setup_app_from_import app_name, config_dir, config_fn
    setup_ref_data_app_nfs
  end

  # Create the NFS container directory for the ref-data app type, if the app type exists.
  # @return [Admin::AppType, nil] the ref-data app type, or nil if it does not exist
  def self.setup_ref_data_app_nfs
    app_name = 'ref-data'
    a = Admin::AppType.active.find_by(name: app_name)
    unless a
      puts 'No ref-data app to create nfs store directories for'
      return
    end

    # FileUtils.rm_rf "#{NfsStore::Manage::Filesystem.nfs_store_directory}/gid601/app-type-#{a.id}"
    FileUtils.mkdir_p "#{NfsStore::Manage::Filesystem.nfs_store_directory}/gid601/app-type-#{a.id}/containers"
    a
  end

  # Create a directory in the NFS store for each group ID in the filesystem's group range.
  # @return [void]
  def self.setup_nfs_group_directories
    NfsStore::Manage::Filesystem.group_id_range.each do |i|
      check_dir = File.join(NfsStore::Manage::Filesystem.nfs_store_directory,
                            "#{NfsStore::Manage::Group::NfsMountNamePrefix}#{i}")
      FileUtils.mkdir_p check_dir
    end
  end

  # Delete and recreate the NFS store and temporary directories, including group and ref-data directories.
  #
  # This removes any existing contents of the NFS store.
  #
  # @return [void]
  def self.setup_nfs_directories
    FileUtils.rm_rf NfsStore::Manage::Filesystem.nfs_store_directory
    FileUtils.mkdir_p NfsStore::Manage::Filesystem.nfs_store_directory
    setup_nfs_group_directories
    FileUtils.rm_rf NfsStore::Manage::Filesystem.temp_directory
    FileUtils.mkdir_p NfsStore::Manage::Filesystem.temp_directory
    setup_ref_data_app_nfs
  end

  # Run each SQL file through +psql+ against the test database, in order.
  #
  # @param [Pathname, String] sql_source_dir location of the SQL files, relative to the Rails root
  # @param [Array<String>] sql_files file names to run from +sql_source_dir+
  # @return [void]
  def self.setup_app_db(sql_source_dir, sql_files)
    sql_files.each do |fn|
      sqlfn = Rails.root.join(sql_source_dir, fn)
      puts "Running psql: #{sqlfn}"
      host_arg = '-h "${USE_PG_HOST}"' if ENV['USE_PG_HOST']
      user_arg = '-U ${USE_PG_UNAME}' if ENV['USE_PG_UNAME']
      # Runs psql in a subprocess, so SQL errors do not raise here and need checking separately
      `PGOPTIONS='--search_path=ml_app --client-min-messages=warning' psql -v ON_ERROR_STOP=ON -d #{db_name} #{user_arg} #{host_arg} < "#{sqlfn}"`
    rescue ActiveRecord::StatementInvalid => e
      puts "Exception due to PG error?... #{e}"
    end
  end

  # Create or replace the +dynamic.view_activity_labels+ view, which the activity log implementation uses to read
  # labels from each log's +extra_log_types+. The view is not part of the app config, so it is created here.
  # @return [void]
  def self.create_view_activity_labels
    ActiveRecord::Base.connection.execute <<~'SQL'
      CREATE SCHEMA IF NOT EXISTS dynamic;
      CREATE OR REPLACE VIEW "dynamic".view_activity_labels
      AS SELECT t.id AS activity_log_id,
          t.disabled,
          t.table_name,
          t.matches[1] AS extra_log_type,
          t.matches[2] AS label
        FROM ( SELECT activity_logs.id,
                  activity_logs.disabled,
                  activity_logs.table_name,
                  regexp_matches(activity_logs.extra_log_types::text, '[\\A\r\n]+([a-z_]+):[ &a-zA-Z_]*[\r\n]+(?:[\s#]+(?:<<:|#)[^\r\n]+[\r\n]+)*[\s]+label: ([^\r\n]+)'::text, 'g'::text) AS matches
                FROM ml_app.activity_logs) t
        ORDER BY t.id;
    SQL
  end

  # Create the spec tally table in +ml_app+ if it is missing, then return its rows.
  #
  # The table records which global setups have been run.
  #
  # @return [Array<Hash>] rows of the spec tally table, with +name+ and +updated_at+
  def self.check_spec_db
    tn = SpecTallyTable
    unless Admin::MigrationGenerator.table_or_view_exists_in_schema?(tn, 'ml_app')
      sqlfn = "create table if not exists ml_app.#{tn} (name varchar, updated_at timestamp);"
      host_arg = '-h "${USE_PG_HOST}"' if ENV['USE_PG_HOST']
      user_arg = '-U ${USE_PG_UNAME}' if ENV['USE_PG_UNAME']
      `PGOPTIONS='--search_path=ml_app --client-min-messages=warning' psql -v ON_ERROR_STOP=ON -d #{db_name} #{user_arg} #{host_arg} -c "#{sqlfn}"`
    end

    res = ActiveRecord::Base.connection.execute("select * from ml_app.#{tn};")
    res = res.to_a
  end

  # Check whether a global setup has been recorded in the spec tally table.
  # @param [String] name setup name, such as +'app_setup'+
  # @return [Boolean]
  def self.spec_tally_done?(name)
    spec_tally_names.include?(name)
  end

  # Get the names of the global setups recorded in the spec tally table.
  # @return [Array<String>]
  def self.spec_tally_names
    check_spec_db.map { |r| r['name'] }
  end

  # Record that a global setup has completed, in the spec tally table.
  # @param [String] name setup name, such as +'app_setup'+
  # @param [Time] updated_at timestamp stored with the entry
  # @return [void]
  def self.add_to_spec_db(name, updated_at: Time.now)
    res = ActiveRecord::Base.connection.execute("insert into #{SpecTallyTable} (name, updated_at) values ('#{name}', '#{updated_at}');")
  end

  # Import an app type from a JSON or YAML config file, as the auto admin.
  #
  # Before importing, activity logs named +name+ are disabled, except one, so the import does not see duplicates.
  #
  # @param [String] name app type name to import as
  # @param [Pathname, String] config_dir directory containing the config file, relative to the Rails root
  # @param [String] config_fn config file name; its extension (+json+ or +yaml+) sets the format
  # @return [Array] the result of +Admin::AppTypeImport.import_config+, as +[app_type, results]+
  def self.setup_app_from_import(name, config_dir, config_fn)
    admin = auto_admin

    als = ActivityLog.active.where(name:)
    # Keep one activity log with this name, so the import does not see duplicates
    als.where('id <> ?', als.first&.id).update_all(disabled: true) if als.count != 1
    reload_configs
    format = config_fn.split('.').last.to_sym

    res = Admin::AppTypeImport.import_config(File.read(Rails.root.join(config_dir, config_fn)),
                                             admin,
                                             name:,
                                             format:,
                                             force_update: true)

    reload_configs

    res
  end

  # Allow live network requests and print each outgoing request with its stubbing instructions and response.
  #
  # Used only to get responses from live API requests so they can be made into +stub_request+ arguments.
  # The logging stays active for the rest of the run, since WebMock is not reset.
  #
  # @return [void]
  def self.get_webmock_responses
    WebMock.allow_net_connect!
    WebMock.after_request do |request_signature, response|
      stubbing_instructions =
        WebMock::RequestSignatureSnippet
        .new(request_signature)
        .stubbing_instructions
      begin
        json = JSON.parse(response.body)
      rescue JSON::ParserError
        json = response.body
      end
      parsed_body = json
      puts '===== outgoing request ======================='
      puts stubbing_instructions
      puts
      puts 'parsed body:'
      puts
      pp parsed_body
      puts 'response headers'
      puts
      puts response.headers
      puts
      puts '=============================================='
      puts
    end
  end

  # Run the procs registered with {add_to_extra_setups}, in the order they were added.
  # Used for environment specific setups from "sourced" specs.
  # @return [void]
  def self.run_extra_setups
    @@extra_setups ||= []
    @@extra_setups.each do |setup_proc|
      puts 'Running extra setup...'
      setup_proc.call
    end
  end

  # Register a proc to run later with {run_extra_setups}. Used by environment specific "sourced" specs.
  # @param [Proc] block proc to call when the extra setups run
  # @return [void]
  def self.add_to_extra_setups(block)
    @@extra_setups ||= []
    @@extra_setups << block
  end

  # Summarise the seed tables, so changes made during a test can be detected.
  #
  # For each table this records the row count, the latest +updated_at+, and an md5 hash of the
  # +id+ and +disabled+ values.
  #
  # @return [Hash{String => Hash}] the summary for each table, keyed by table name
  def self.seed_database_info
    put_now 'Getting seed database info'
    table_list = %w[app_types app_configurations message_templates
                    page_layouts
                    reports activity_logs external_identifiers accuracy_scores
                    general_selections item_flag_names protocols sub_processes protocol_events]

    # excluded [masters users user_access_controls user_roles]

    results = {}
    table_list.each do |table|
      sql = <<~SQL
        SELECT count(*) "count", max(updated_at) "max_updated_at", md5(string_agg(id::text || ':' || coalesce(disabled::text,'-'), ',' ORDER BY id)) "md5"
        from #{table};
      SQL
      results[table] = ActiveRecord::Base.connection.execute(sql).first.to_h
    end

    put_now 'Finished getting seed database info'

    results
  end

  # The seed database summary captured by {seed_database}, used as the baseline for later comparisons
  # @return [Hash{String => Hash}, nil] the baseline summary, or nil if {seed_database} has not run
  def self.orig_seed_database_info
    @orig_seed_database_info
  end

  # Check whether the current seed database summary matches the baseline, with no entry that differs from it.
  # @return [Boolean]
  def self.seed_database_info_correct?
    (seed_database_info.to_a - orig_seed_database_info.to_a).empty?
  end

  # The entries of the current seed database summary that differ from the baseline.
  # @return [Hash] the differing entries, keyed by table name
  def self.seed_database_info_diff
    (seed_database_info.to_a - orig_seed_database_info.to_a).to_h
  end

  # Seed the database once per suite run, then capture the seed summary as the baseline.
  #
  # Seeding is recorded in the spec tally table, so it is skipped if it has already run.
  #
  # @return [Hash{String => Hash}] the baseline seed database summary
  def self.seed_database
    put_now 'Seeding database'
    unless SetupHelper.spec_tally_done?('seed_database')
      SeedSupport.setup
      SetupHelper.add_to_spec_db('seed_database')
    end
    put_now 'Seeded database'
    @orig_seed_database_info = seed_database_info
  end

  # Record a change to the seed database, if its summary no longer matches the baseline.
  # @param [String, Array] caller_info description of the code that made the change, typically from +caller+
  # @return [void]
  def self.record_seed_database_info_change(caller_info)
    return if SetupHelper.seed_database_info_correct?

    seed_database_info_changes << [caller_info, SetupHelper.seed_database_info_diff]
  end

  # Changes recorded by {record_seed_database_info_change}.
  # @return [Array<Array(Object, Hash)>] pairs of caller info and the differing summary entries
  def self.seed_database_info_changes
    @seed_database_info_changes ||= []
  end
end
