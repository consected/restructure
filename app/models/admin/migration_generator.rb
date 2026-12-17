# frozen_string_literal: true

require 'timeout'
require 'time'
#
# Provides database level functionality to support dynamic migration generation
# and functions that are used to access features of the database across the application.
class Admin::MigrationGenerator
  DefaultSchemaOwner = Settings::DefaultSchemaOwner
  DefaultMigrationSchema = Settings::DefaultMigrationSchema
  MIGRATION_TIMESTAMP_MUTEX = Mutex.new
  # Data dictionary rows change without any migration, so the cached copy must expire
  DataDicCacheTTL = 5.minutes

  # Named binds are quoted by ActiveRecord::Base.sanitize_sql_array when each query runs
  TABLES_AND_VIEWS_SQL = <<~SQL.squish
    select table_schema "schema_name", table_name from information_schema.tables
    where table_schema IN (:schemas)
    and table_catalog = :database
    UNION
    select table_schema "schema_name", table_name from information_schema.views
    where table_schema IN (:schemas)
    and table_catalog = :database
    UNION
    select schemaname "schema_name", matviewname "table_name" from pg_matviews
    where schemaname IN (:schemas)
    order by "schema_name", table_name
  SQL

  VIEWS_REFERENCING_TABLE_SQL = <<~SQL.squish
    select
      u.view_schema "schemaname",
      u.view_name "viewname",
      u.table_schema referenced_table_schema,
      u.table_name referenced_table_name,
      v.view_definition
    from information_schema.view_table_usage u
    join information_schema.views v on u.view_schema = v.table_schema
      and u.view_name = v.table_name
    where u.table_schema not in ('information_schema', 'pg_catalog')
      and u.table_name = :table_name
      and u.table_schema = :schema_name
    order by u.view_schema, u.view_name
  SQL

  VIEWS_SQL = <<~SQL.squish
    select table_schema "schema_name", table_name from information_schema.views
    where table_schema IN (:schemas)
    and table_catalog = :database
    order by "schema_name", table_name
  SQL

  MATERIALIZED_VIEWS_SQL = <<~SQL.squish
    select schemaname "schema_name", matviewname "table_name" from pg_matviews
    where schemaname IN (:schemas)
    order by "schema_name", "table_name"
  SQL

  COLUMN_COMMENTS_SQL = <<~SQL.squish
    SELECT
        n.nspname "schema_name",
        c.relname "table_name",
        a.attname "column_name",
        pg_catalog.col_description(c.oid, a.attnum::int) AS column_comment
    FROM
        pg_catalog.pg_attribute a
    INNER JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
    INNER JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE
        c.relkind IN ('r', 'p', 'v', 'm', 'f') AND
        a.attnum > 0 AND
        NOT a.attisdropped AND
        n.nspname IN (:schemas) AND
        pg_catalog.col_description(c.oid, a.attnum::int) IS NOT NULL
    ;
  SQL

  SCHEMAS_IN_DB_SQL = <<~SQL.squish
    SELECT schema_name FROM information_schema.schemata;
  SQL

  FOREIGN_KEYS_SQL = <<~SQL.squish
    SELECT
      o.conname AS constraint_name,
      (SELECT nspname FROM pg_namespace WHERE oid=m.relnamespace) AS source_schema,
      m.relname AS source_table,
      (SELECT a.attname FROM pg_attribute a WHERE a.attrelid = m.oid AND a.attnum = o.conkey[1] AND a.attisdropped = false) AS source_column,
      (SELECT nspname FROM pg_namespace WHERE oid=f.relnamespace) AS target_schema,
      f.relname AS target_table,
      (SELECT a.attname FROM pg_attribute a WHERE a.attrelid = f.oid AND a.attnum = o.confkey[1] AND a.attisdropped = false) AS target_column
    FROM
      pg_constraint o LEFT JOIN pg_class f ON f.oid = o.confrelid LEFT JOIN pg_class m ON m.oid = o.conrelid
    WHERE
      o.contype = 'f' AND o.conrelid IN (SELECT oid FROM pg_class c WHERE c.relkind = 'r');
  SQL

  OBJ_DESCRIPTION_SQL = 'select obj_description(CAST(:table_name AS regclass)) c'

  attr_accessor :db_migration_schema, :table_name, :all_implementation_fields,
                :table_comments, :no_master_association, :prev_table_name, :belongs_to_model,
                :allow_migrations, :db_configs, :resource_type, :view_sql, :all_referenced_tables,
                :class_name, :dynamic_def, :app_type_name, :view_sql_changed, :no_user_id,
                :view_skip_updates

  #
  # Root directory for generated app migrations
  # @return [String]
  def self.app_migrations_root
    return 'db/app_migrations' unless Rails.env.test?

    "tmp/app_migrations_test#{ENV['TEST_ENV_NUMBER']}#{ENV['TEST_ENV_SET']}"
  end

  def initialize(db_migration_schema, table_name: nil, class_name: nil,
                 all_implementation_fields: nil, table_comments: nil,
                 no_master_association: nil, prev_table_name: nil, belongs_to_model: nil, db_configs: nil,
                 resource_type: nil,
                 view_sql: nil,
                 view_sql_changed: nil,
                 view_skip_updates: nil,
                 allow_migrations: nil,
                 all_referenced_tables: nil,
                 dynamic_def: nil,
                 no_user_id: nil)
    self.db_migration_schema = db_migration_schema
    self.table_name = table_name
    self.class_name = class_name
    self.prev_table_name = prev_table_name
    self.resource_type = resource_type
    self.all_implementation_fields = all_implementation_fields
    self.table_comments = table_comments
    self.no_master_association = no_master_association
    self.no_user_id = no_user_id
    self.belongs_to_model = belongs_to_model
    self.db_configs = db_configs
    self.view_sql = view_sql
    self.view_sql_changed = view_sql_changed
    self.view_skip_updates = view_skip_updates
    self.all_referenced_tables = all_referenced_tables
    self.dynamic_def = dynamic_def

    self.allow_migrations = allow_migrations
    self.allow_migrations = Settings::AllowDynamicMigrations if allow_migrations.nil?
    super()
  end

  #
  # Simply return the current connection
  def self.connection
    ActiveRecord::Base.connection
  end

  #
  # Get the app's schema search path and make it into a simple array
  # @return [Array]
  def self.current_search_paths
    connection.schema_search_path.split(',').map(&:strip)
  end

  #
  # Get the current database name for the connection
  # @return [String]
  def self.current_database
    connection.current_database
  end

  #
  # Generate a migration timestamp (YYYYmmddHHMMSS) that is later than the current time,
  # any timestamp issued earlier in this process, and the timestamps of existing migrations in dirname
  def self.next_migration_timestamp(dirname)
    MIGRATION_TIMESTAMP_MUTEX.synchronize do
      # Local system time, matching the local zone that Time.strptime uses for existing timestamps
      current_time = Time.now.getlocal
      previous_time = @last_migration_timestamp && Time.strptime(@last_migration_timestamp, '%Y%m%d%H%M%S')
      existing_times = if Dir.exist?(dirname)
                         Dir.glob('*.rb', base: dirname).filter_map do |filename|
                           timestamp = filename[/\A(\d{14})_/, 1]
                           Time.strptime(timestamp, '%Y%m%d%H%M%S') if timestamp
                         end
                       else
                         []
                       end
      timestamps = [current_time]
      timestamps << (previous_time + 1) if previous_time
      timestamps << (existing_times.max + 1) if existing_times.any?
      @last_migration_timestamp = timestamps.max.strftime('%Y%m%d%H%M%S')
    end
  end

  # Get the current list of table and views with the schema they belong to
  # This is limited to the current transaction visibility
  # @return [Array(Hash {schema_name, table_name})] array of schema_name and table_name hashes for each table
  def self.tables_and_views
    @tables_and_views ||= begin
      binds = { schemas: current_search_paths, database: current_database }
      connection.execute(ActiveRecord::Base.sanitize_sql_array([TABLES_AND_VIEWS_SQL, binds]))
    end
  end

  #
  # Does a table or view exist in the named schema, based on cached table and view names
  # @param [String] table_name - table or view name
  # @param [String] schema_name
  # @return [truthy | nil]
  def self.table_or_view_exists_in_schema?(table_name, schema_name)
    tables_and_views.find do |t|
      t['table_name'] == table_name && t['schema_name'] == schema_name
    end
  end

  #
  # Return a hash keyed by table name and value schema name
  # When a table exists in multiple schemas, the first schema in the search path takes precedence
  # @return [Hash{String=>String}]
  def self.table_schema_hash
    search_path = current_search_paths
    result = {}

    # Build hash by iterating through tables, but only set value if not already set
    # This ensures that when we encounter a table in multiple schemas, the first one
    # in the search path wins (assuming tables_and_views are ordered by schema_name)
    # We need to sort by search path order to ensure correct precedence
    tables_and_views.sort_by { |t| [search_path.index(t['schema_name']) || 999, t['table_name']] }.each do |t|
      table_name = t['table_name']
      schema_name = t['schema_name']

      # Only set if not already present - first occurrence (earliest in search path) wins
      result[table_name] ||= schema_name
    end

    result
  end

  #
  # Get the views (as opposed to tables) with the schema they belong to, in the schemas visible to the app
  # @return [Array(Hash {schema_name, table_name})]
  def self.views
    @views ||= begin
      binds = { schemas: current_search_paths, database: current_database }
      connection.execute(ActiveRecord::Base.sanitize_sql_array([VIEWS_SQL, binds]))
    end
  end

  #
  # Get the materialized views with the schema they belong to, in the schemas visible to the app.
  # Materialized views are not reported by information_schema, so they are read from pg_matviews.
  # @return [Array(Hash {schema_name, table_name})]
  def self.materialized_views
    @materialized_views ||= begin
      binds = { schemas: current_search_paths }
      connection.execute(ActiveRecord::Base.sanitize_sql_array([MATERIALIZED_VIEWS_SQL, binds]))
    end
  end

  #
  # Is the named table or view a (non-materialized) view in the schema, based on cached view names
  # @param [String] table_name
  # @param [String] schema_name
  # @return [true | false]
  def self.view_in_schema?(table_name, schema_name)
    view_keys.include?([schema_name, table_name])
  end

  #
  # Is the named table or view a materialized view in the schema, based on cached names
  # @param [String] table_name
  # @param [String] schema_name
  # @return [true | false]
  def self.materialized_view_in_schema?(table_name, schema_name)
    materialized_view_keys.include?([schema_name, table_name])
  end

  def self.view_keys
    @view_keys ||= views.to_set { |v| [v['schema_name'], v['table_name']] }
  end
  private_class_method :view_keys

  def self.materialized_view_keys
    @materialized_view_keys ||= materialized_views.to_set { |v| [v['schema_name'], v['table_name']] }
  end
  private_class_method :materialized_view_keys

  #
  # Reset the memoized tables and views value
  def self.tables_and_views_reset!
    @tables_and_views = nil
    @views = nil
    @materialized_views = nil
    @view_keys = nil
    @materialized_view_keys = nil
  end

  def self.invalidate_definition_metadata_cache!(table_names:)
    Rails.cache.delete("db_column_comments-#{Application.version}")
    Rails.cache.delete("db_foreign_keys-#{Application.version}")
    table_names.compact.uniq.each do |table_name|
      # data_dic caches by basename, which is the table name without its _datadic suffix
      [table_name, table_name.to_s.delete_suffix('_datadic')].uniq.each do |basename|
        Rails.cache.delete("db_data_dic-#{basename}-#{Application.version}")
      end
    end
  end

  #
  # Get the database comment for the table
  # @param [String] table_name
  # @param [String] schema_name - optional schema name
  # @return [String]
  def self.table_comment(table_name, schema_name = nil)
    tn = []
    tn << schema_name if schema_name
    tn << table_name
    tn = tn.join('.')
    connection.table_comment(tn)
  end

  #
  # Get and cache database comments for all columns for all tables
  # in the search path.
  # Each entry is a Hash: { schema_name: , table_name: , column_name: , column_comment: }
  # @param force [Boolean] re-run the catalog query and replace the cached result
  # @return [Array{Hash}]
  def self.column_comments(force: false)
    schemas = current_search_paths
    # Don't cache an empty result for an empty search path, as it would hide comments once the path is restored
    return [] if schemas.empty?

    Rails.cache.fetch("db_column_comments-#{Application.version}", force:) do
      res = connection.execute(ActiveRecord::Base.sanitize_sql_array([COLUMN_COMMENTS_SQL, { schemas: schemas }]))
      res.to_a
    end
  end

  def self.views_referencing_table(schema_name, table_name)
    binds = { schema_name:, table_name: }
    res = connection.execute(ActiveRecord::Base.sanitize_sql_array([VIEWS_REFERENCING_TABLE_SQL, binds]))
    res.to_a
  end

  def self.schemas_in_db
    res = connection.execute(SCHEMAS_IN_DB_SQL)
    res.pluck('schema_name')
  end

  #
  # Returns a list of foreign key definitions for all tables in the database, across all schemas.
  # Returns an array of hashes that link source and target:
  # { constraint_name: , source_schema: , source_table: , source_column: ,
  #   target_schema: , target_table: , target_column: }
  # @return [Array {Hash}]
  def self.foreign_keys
    Rails.cache.fetch("db_foreign_keys-#{Application.version}") do
      res = connection.execute(FOREIGN_KEYS_SQL)
      res.to_a
    end
  end

  #
  # The name of a reference view for the target table
  # Views provide a way to get a simple record linking referenced tables
  # @param [String] to_table_name
  # @return [String]
  def self.reference_view_name(table_name, to_table_name)
    tn = table_name.sub('activity_log_', 'al_')
    ttn = to_table_name.sub('activity_log_', 'al_')
    "#{ttn}_from_#{tn}".first(Settings::MaxPostgresIdentifierLength)
  end

  #
  # Generate a data dictionary table name related to the provided table name
  # and check if it exists.
  # If it does, run a query to retrieve the full data dictionary content as an array,
  # caching it for future use.
  # @param [String] basename
  # @param [true|false] nil_if_empty - return a nil result rather than empty array
  # @return [Array{Hash}] - return results
  def self.data_dic(basename, nil_if_empty: false)
    ddtab = tables_and_views.find { |tn| tn['table_name'] == "#{basename}_datadic" }
    return unless ddtab

    ddtab = ddtab['table_name']

    Rails.cache.fetch("db_data_dic-#{basename}-#{Application.version}", expires_in: DataDicCacheTTL) do
      # Identifiers cannot be bound as parameters, so the table name is quoted instead
      res = connection.execute("SELECT * FROM #{connection.quote_table_name(ddtab)};")
      res = res.to_a
      res = nil if nil_if_empty && res.blank?
      res
    end
  end

  #
  # Check the database for the table existing
  # This is potentially more current than #tables_and_views, which might be limited by the
  # current transaction or cached result
  # @param [String] table_name
  # @return [Boolean]
  def self.table_exists?(table_name)
    ActiveRecord::Base.connection.schema_cache.clear!
    connection.table_exists?(table_name)
  end

  #
  # Check the database for the table or view existing
  # This is potentially more current than #tables_and_views, which might be limited by the
  # current transaction or cached result
  # @param [String] table_name
  # @return [Boolean]
  def self.table_or_view_exists?(table_name)
    connection.table_exists?(table_name) || connection.view_exists?(table_name)
  end

  #
  # Check the database for the view existing
  # This is potentially more current than #tables_and_views, which might be limited by the
  # current transaction or cached result
  # @param [String] table_name
  # @return [Boolean]
  def self.view_exists?(table_name)
    ActiveRecord::Base.connection.schema_cache.clear!
    connection.view_exists?(table_name)
  end

  #
  # Generate the table name for the history table based on the current table name
  # @param [String] table_name
  # @return [String]
  def self.history_table_name_for(table_name)
    "#{table_name.singularize}_history"
  end

  #
  # Generate the field name used as a foreign key back onto the this table
  # based on the table name
  # @param [String] table_name
  # @return [String]
  def self.history_table_id_attr_for(table_name)
    "#{table_name.singularize}_id"
  end

  #
  # Get all the column names for a specified table
  # @param [String] table_name
  # @return [Array{String}]
  def self.table_column_names(table_name)
    connection.columns(table_name).map(&:name)
  end

  #
  # Get the primary key for a database table definition.
  # Raises an exception if the table does not exist.
  # @param [String] schema_name
  # @param [String] table_name
  # @return [String|nil] the column name or nil if not found
  def self.find_primary_key(schema_name, table_name)
    sql = <<~SQL.squish
      SELECT
        pg_attribute.attname as column_name
      FROM pg_index, pg_class, pg_attribute, pg_namespace
      WHERE
        pg_class.oid = $1::regclass
        AND indrelid = pg_class.oid
        AND pg_class.relnamespace = pg_namespace.oid
        AND pg_attribute.attrelid = pg_class.oid
        AND pg_attribute.attnum = any(pg_index.indkey)
        AND indisprimary;
    SQL

    type = ActiveModel::Type::String.new
    schema_and_table = "#{schema_name}.#{table_name}"
    binds = [
      ActiveRecord::Relation::QueryAttribute.new('schema_and_table', schema_and_table, type)
    ]

    result = connection.exec_query sql, 'SQL', binds
    result.first&.fetch('column_name')
  end

  #
  # Wrap ActiveRecord::MigrationContext since its interface changes between Rails 5, 6 and 7
  # @return [ActiveRecord::MigrationContext] for the specified migration dirname
  def self.migration_context(dirname)
    connection_pool = ActiveRecord::Tasks::DatabaseTasks.migration_connection_pool
    schema_migration = ActiveRecord::SchemaMigration.new(connection_pool)
    ActiveRecord::MigrationContext.new(dirname, schema_migration)
  end

  #
  # Run the migrations, then reset the tables and views memo and drop the cached database metadata.
  # The cached metadata is left alone if the migration fails.
  # @param [Array{String}] table_names - tables whose cached data dictionary contents may have changed
  def self.migrate(dirname = nil, do_migration: nil, table_names: [])
    msg = "Running migration from #{dirname}"
    Rails.logger.warn msg
    ExceptionExtensions.puts_or_tmp_log msg

    Admin::MigrationConnection.migrate(dirname, do_migration:)
    tables_and_views_reset!
    # The migration may have changed comments, foreign keys or data dictionary tables
    invalidate_definition_metadata_cache!(table_names:)
  end

  #
  # Create a migration to add a schema
  # @param [String] export_type - a suffix to add to the migration name,
  #                               such as 'app-export'
  def add_schema(export_type = nil)
    if db_migration_schema.blank?
      Rails.logger.warn 'Skipping schema migration generation because the schema name is blank.'
      return
    end

    mig_text = schema_generator_script(db_migration_schema, 'create')
    write_db_migration mig_text, "#{db_migration_schema}_schema", export_type:
  end

  #
  # Standard columns are used when running migrations, to avoid user specified columns
  # duplicating standard app columns for current table_name
  # @return [Array]
  def standard_columns
    pset = %w[id created_at updated_at contactid
              extra_log_type admin_id]

    pset << 'user_id' unless no_user_id

    # Only add in the master_id if the master is a foreign key, not a standard integer field
    # so that we treat the field correctly in comparisons of new - old
    pset << 'master_id' if master_fk?

    pset += ["#{table_name.singularize}_table_id", "#{table_name.singularize}_id"]
    pset
  end

  #
  # Get the table or view comment for the current table_name
  # @return [String | nil]
  def table_or_view_comment
    ActiveRecord::Base.connection.schema_cache.clear!
    if self.class.view_exists?(table_name)
      res = self.class.connection.execute(
        ActiveRecord::Base.sanitize_sql_array([OBJ_DESCRIPTION_SQL, { table_name: table_name }])
      )
      res[0]['c']
    else
      ActiveRecord::Base.connection.table_comment(table_name)
    end
  rescue StandardError
    nil
  end

  #
  # Identify change to database table or view comment based on the
  # current table_comments configuration.
  # Ensure the comment is not nil, to avoid accidentally breaking the migration
  # @return [String|nil] - new comment, or nil if unchanged
  def table_comment_changes
    comment = table_or_view_comment || ''
    new_comment = table_comments[:table] || ''
    return unless comment != new_comment

    new_comment
  end

  #
  # Identify changes to database table column comments
  # based on the current table_comments configuration
  # @return [Hash|nil] changed comments keyed by column name, or nil if the columns cannot be read
  def fields_comments_changes
    begin
      cols = if self.class.table_or_view_exists?(table_name)
               table_columns
             else
               migration_fields_array
             end
    rescue StandardError
      return
    end

    fields_comments = table_comments[:fields] || {}
    new_comments = {}

    fields_comments.each do |k, v|
      col = cols.select { |c| c.name == k.to_s }.first
      new_comments[k] = v if col && col.comment != v
    end

    new_comments
  end

  #
  # Get the SELECT definition of a view or materialized view from Postgres,
  # or nil if it doesn't exist
  # @param [String] schema
  # @param [String] view_name
  # @return [String | nil]
  def self.view_definition(schema, view_name)
    # pg_get_viewdef works for both views and materialized views
    sql = <<~SQL.squish
      select pg_get_viewdef(c.oid) as definition
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      where c.relname = $1 and n.nspname = $2 and c.relkind in ('v', 'm');
    SQL

    type  = ActiveModel::Type::String.new
    binds = [
      ActiveRecord::Relation::QueryAttribute.new('viewname', view_name, type),
      ActiveRecord::Relation::QueryAttribute.new('schemaname', schema, type)
    ]

    res = connection.exec_query sql, 'SQL', binds
    res.first && res.first['definition']
  end

  #
  # Get the SELECT definition of views matching a LIKE pattern from Postgres (not materialized views)
  # @param [String] schema
  # @param [String] view_name
  # @return [Array]
  def self.view_definitions(schema, view_name)
    sql = <<~SQL.squish
      select schemaname, viewname, definition
      from pg_views
      where viewname LIKE $1 and schemaname = $2;
    SQL

    type  = ActiveModel::Type::String.new
    binds = [
      ActiveRecord::Relation::QueryAttribute.new('viewname', view_name, type),
      ActiveRecord::Relation::QueryAttribute.new('schemaname', schema, type)
    ]

    connection.exec_query sql, 'SQL', binds
  end

  def table_columns
    ActiveRecord::Base.connection.columns(table_name)
  end

  #
  # Find field changes, returning an array of arrays:
  # [ [added], [removed], [changed], [old_colnames] ]
  # or nil if the existing table columns cannot be read
  # @return [Array|nil]
  # Known limitation (follow-up): for a renamed table, the existing columns are read using the new
  # table name, which does not exist yet, so this returns nil. A fix must make both table_columns and
  # standard_columns use prev_table_name, otherwise existing id columns are reported as removed.
  def field_changes
    begin
      cols = table_columns
      old_colnames = cols.map(&:name) - standard_columns
      old_colnames = old_colnames.reject { |f| f.index(/^embedded_report_|^placeholder_/) }
    rescue StandardError
      return
    end

    fields = migration_fields_array
    new_colnames = fields.map(&:to_s) - standard_columns

    added = new_colnames - old_colnames
    removed = old_colnames - new_colnames
    changed = {}
    db_configs.each do |k, v|
      current_type = cols.find { |c| c.name == k.to_s }&.type
      next unless v[:type] && current_type

      expected_type = v[:type]&.to_sym
      alt_current_type = nil
      alt_current_type = :timestamp if current_type == :datetime
      changed[k.to_s] = expected_type if current_type != expected_type && alt_current_type != expected_type
    end

    if belongs_to_model
      belongs_to_model_id = "#{belongs_to_model}_id"
      removed -= [belongs_to_model_id]
    end

    [added, removed, changed, old_colnames]
  end

  #
  # Has the configured table name changed?
  # @return [true|false]
  def table_name_changed
    prev_table_name && (prev_table_name != table_name)
  end

  #
  # Has the no_master_association setting changed, often based on
  # the dynamic model foreign key being blank
  # @return [true|false]
  def no_master_association_changed?
    prev_no_master_association = !master_fk?
    prev_no_master_association != !!no_master_association
  end

  #
  # Does a master_id column appear as a foreign key?
  # @return [true|false]
  def master_fk?
    !!self.class.connection.foreign_keys(table_name).find { |f| f.column == 'master_id' }
  end

  #
  # Content for a migration file for a table update
  # @return [String|nil] content, or nil if there are no changes to apply
  def migration_update_table
    added, removed, changed, prev_fields = field_changes

    if table_comments
      new_table_comment = table_comment_changes
      new_fields_comments = fields_comments_changes
    end

    unless added.present? || removed.present? || changed.present? ||
           new_table_comment || new_fields_comments.present? || table_name_changed || no_master_association_changed?
      return
    end

    new_fields_comments ||= {}

    <<~ARCONTENT
      self.no_master_association = #{!!no_master_association}
      #{"    self.prev_table_name = #{prev_table_name.to_s.inspect}" if table_name_changed}
      #{'    update_table_name' if table_name_changed}
      #{"    self.prev_fields = #{(prev_fields || []).map(&:to_sym).inspect}" unless table_name_changed}
          # added: #{added}
          # removed: #{removed}
          # changed type: #{changed}
      #{"    # new table comment: #{new_table_comment.gsub("\n", '\n')}" if new_table_comment}
      #{"    # new fields comments: #{new_fields_comments.keys}" if new_fields_comments.present?}
          update_fields
    ARCONTENT
  end

  #
  # Content for a migration file for a view update
  # @return [String]
  def migration_update_view
    _added, _removed, _changed, prev_fields = field_changes

    if table_comments
      new_table_comment = table_comment_changes
      new_fields_comments = fields_comments_changes
    end

    new_fields_comments ||= {}

    <<~ARCONTENT
      #{"    self.prev_table_name = #{prev_table_name.to_s.inspect}" if table_name_changed}
      #{'    update_table_name' if table_name_changed}
          self.prev_fields = #{(prev_fields || []).map(&:to_sym).inspect}
      #{"    # new table comment: #{new_table_comment.gsub("\n", '\n')}" if new_table_comment}
      #{"    # new fields comments: #{new_fields_comments.keys}" if new_fields_comments.present?}
          create_or_update_dynamic_model_view
    ARCONTENT
  end

  #
  # All user defined fields expected by the dynamic definition
  # @return [Array{String}]
  def migration_fields_array
    fields = all_implementation_fields
    fields.reject { |f| f.index(/^embedded_report_|^placeholder_/) }
  end

  #
  # Content representing the setting of key attributes for the migration
  # @return [String]
  def migration_set_attribs
    tcs = table_comments || {}

    if view_sql.present?
      # The quoted heredoc delimiter stops Ruby processing backslash escapes in view_sql,
      # so the installed view matches the saved SQL exactly
      view_sql_text = <<~VSTEXT
        self.view_sql = <<~'VIEWSQL'
          #{view_sql}
        VIEWSQL

        self.view_sql_changed = #{!!view_sql_changed}
        self.view_skip_updates = #{!!view_skip_updates}
      VSTEXT
    end

    # Avoid table comments from appearing as 'null'
    # inspect (not to_json) escapes interpolation syntax, so the comment is stored as text when the migration loads
    tcs[:table] ||= ''

    <<~SETATTRIBS
          self.schema = #{db_migration_schema.to_s.inspect}
          self.table_name = #{table_name.to_s.inspect}
          self.class_name = #{class_name.to_s.inspect}
          self.fields = #{migration_fields_array.map(&:to_sym).inspect}
          self.table_comment = #{tcs[:table].inspect}
          self.fields_comments = #{(tcs[:fields] || {}).to_h}
          self.db_configs = #{(db_configs || {}).to_h}
          self.no_master_association = #{!!no_master_association}
          self.resource_type = :#{resource_type}
          self.all_referenced_tables = #{(all_referenced_tables || []).to_a}
      #{view_sql_text}
    SETATTRIBS
  end

  #
  # Write a migration file to the migrations directory, if migrations are allowed
  # @param [String] mig_text - the migration text to be written
  # @param [String | Symbol] name - underscored model name
  # @param [String] version - six character alphanumeric version
  # @param [String] mode - "create" or "update" type of migration
  # @param [String] export_type - optionally add a type "--export_type" suffix to the directory, "exports" for example
  # @return [String | nil] full file path, or nil if migrations are not allowed
  def write_db_migration(mig_text, name, version = nil, mode: 'create', export_type: nil)
    return unless allow_migrations

    dirname = db_migration_dirname export_type

    # Ensure we don't get overlapping migration version numbers or class names
    version ||= migration_version
    cname_us = "#{mode}_#{name}_#{version}"
    raise FphsException, "Error in naming of migration #{cname_us}" if cname_us != cname_us.id_underscore

    migtime = self.class.next_migration_timestamp(dirname)
    filepath = "#{dirname}/#{migtime}_#{cname_us}.rb"

    FileUtils.mkdir_p dirname
    File.write(filepath, mig_text)
    @do_migration = filepath
    filepath
  end

  #
  # Does a previous table migration exist in the schema directory?
  # mode='*' for create or update
  # mode='create|update' for the appropriate type to check for
  def previous_table_migration_exists?(name, mode: '*', export_type: nil)
    dirname = db_migration_dirname export_type
    cname_us = "#{mode}_#{name}_??????"
    filepath = "#{dirname}/*_#{cname_us}.rb"
    Dir.glob(filepath).present?
  end

  #
  # Relative path to the migrations directory
  # @param [String] export_type - suffix, for example 'app-export'
  # @return [String]
  def db_migration_dirname(export_type = nil)
    loc = app_type_name || db_migration_schema
    dirname = "#{self.class.app_migrations_root}/#{loc}"
    dirname += "--#{export_type}" if export_type
    dirname
  end

  # Relative path to the failed migrations directory.
  delegate :db_migration_failed_dirname, to: :'Admin::MigrationConnection'

  #
  # Run migrations in the current migration directory specified by #db_migration_dirname,
  # unless migrations are prevented, or not allowed for the schema
  def run_migration
    if Admin::AppTypeImport.prevent_migrations?
      msg = 'Migrations prevented by Admin::AppTypeImport - skipping migration'
      Rails.logger.warn msg
      ExceptionExtensions.puts_or_tmp_log msg
      return
    end

    unless allow_migrations && db_migration_schema != DefaultMigrationSchema
      msg = "Migrations not allowed or targeting (#{db_migration_schema}) default schema " \
            "(#{DefaultMigrationSchema}) - skipping migration"
      Rails.logger.warn msg
      ExceptionExtensions.puts_or_tmp_log msg
      return
    end

    migrate
  end

  def migrate(dirname = nil, do_migration: nil)
    @do_migration = do_migration unless do_migration.nil?
    dirname ||= db_migration_dirname
    self.class.migrate(dirname, do_migration: @do_migration, table_names: [prev_table_name, table_name])
  end

  #
  # Get a base 36 version string derived from the current time, used in migration names
  def migration_version
    @migration_version ||= (Time.now.to_f * 100_000).to_i.to_s(36)
  end

  #
  # Run the appropriate generator script for this type of dynamic definition
  # @param [Class|String] type - class or class name of dynamic definition
  # @param [String|Symbol] mode
  # @return [String] - generated content
  def generator_script(type, mode = 'create')
    send("generator_script_#{type.to_s.underscore}", migration_version, mode)
  end

  def generator_script_activity_log(version, mode = 'create')
    cname = "#{mode}_#{table_name}_#{version}".camelize
    do_create_or_update = case mode
                          when 'create' then 'create_activity_log_tables'
                          when 'create_or_update' then 'create_or_update_activity_log_tables'
                          else
                            migration_update_table
                          end

    <<~CONTENT
      require 'active_record/migration/app_generator'
      class #{cname} < ActiveRecord::Migration[5.2]
        include ActiveRecord::Migration::AppGenerator

        def change
          self.belongs_to_model = #{belongs_to_model.to_s.inspect}
          #{migration_set_attribs}

          #{do_create_or_update}
          create_reference_views
          create_activity_log_trigger
        end
      end
    CONTENT
  end

  def generator_script_dynamic_model(version, mode = 'create')
    cname = "#{mode}_#{table_name}_#{version}".camelize

    table_or_view = view_sql ? 'view' : 'tables'
    do_create_or_update = if mode == 'create'
                            "create_dynamic_model_#{table_or_view}"
                          elsif mode == 'create_or_update'
                            "create_or_update_dynamic_model_#{table_or_view}"
                          elsif table_or_view == 'tables'
                            migration_update_table
                          else
                            migration_update_view
                          end

    <<~CONTENT
      require 'active_record/migration/app_generator'
      class #{cname} < ActiveRecord::Migration[5.2]
        include ActiveRecord::Migration::AppGenerator

        def change
          #{migration_set_attribs}

          #{do_create_or_update}
          #{'create_dynamic_model_trigger' if table_or_view == 'tables'}
        end
      end
    CONTENT
  end

  def generator_script_external_identifier(version, mode = 'create')
    cname = "#{mode}_#{table_name}_#{version}".camelize
    ftype = (dynamic_def.alphanumeric ? 'string' : 'bigint')
    do_create_or_update = if mode == 'create'
                            "create_external_identifier_tables :#{dynamic_def.external_id_attribute}, :#{ftype}"
                          elsif mode == 'create_or_update'
                            'create_or_update_external_identifier_tables ' \
                              ":#{dynamic_def.external_id_attribute}, :#{ftype}"
                          else
                            migration_update_table
                          end

    <<~CONTENT
      require 'active_record/migration/app_generator'
      class #{cname} < ActiveRecord::Migration[5.2]
        include ActiveRecord::Migration::AppGenerator

        def change
          #{migration_set_attribs}

          #{do_create_or_update}
          create_external_identifier_trigger :#{dynamic_def.external_id_attribute}
        end
      end
    CONTENT
  end

  private

  #
  # Content for a migration to create a schema, or nil if the schema name is blank
  def schema_generator_script(schema_name, mode = 'create', owner: DefaultSchemaOwner)
    if schema_name.blank?
      Rails.logger.warn 'Skipping schema migration generation because the schema name is blank.'
      return
    end

    cname = "#{mode}_#{schema_name}_schema_#{migration_version}".camelize

    raise FphsException, "No schema owner provided for schema #{schema_name}" if owner.blank?

    <<~CONTENT
      require 'active_record/migration/app_generator'
      class #{cname} < ActiveRecord::Migration[5.2]
        include ActiveRecord::Migration::AppGenerator

        def change
          self.schema = #{schema_name.to_s.inspect}
          self.owner = #{owner.to_s.inspect}
          create_schema
        end
      end
    CONTENT
  end
end
