# frozen_string_literal: true

require 'rails_helper'

# Verifies dynamic-model, custom, and activity-log reference views survive supported field and
# `view_sql` changes, including transitive dependents, reference-only column additions, and view metadata.
# Saves are refused without removing dependents when they have non-ReStructure rules, triggers,
# materialized views, or explicit grants. Rollbacks refuse dependent views, and recreated activity-log
# references retain comments only for columns that still exist. Grant examples require `fpa_user`.
# Saves run in `before(:all)` because migrations use a separate connection and conflict with
# per-example transactions.
RSpec.describe 'Dynamic model saves with dependent views (issue #1710)', type: :model do
  include ModelSupport

  def schema_name
    'dynamic_test'
  end

  def custom_view_name
    'dep_view_custom_alphas'
  end

  def trigger_exists?(view_name)
    @conn.select_value(
      "SELECT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = '#{schema_name}.#{view_name}'::regclass " \
      "AND tgname = 'view_skip_updates_trig')"
    )
  end

  def view_definition(view_name)
    @conn.select_value("SELECT pg_get_viewdef('#{schema_name}.#{view_name}'::regclass, true)")
  end

  def view_exists?(view_name)
    @conn.select_value("SELECT to_regclass('#{schema_name}.#{view_name}') IS NOT NULL")
  end

  def view_acl(view_name)
    @conn.select_value(
      "SELECT relacl::text FROM pg_class WHERE oid = '#{schema_name}.#{view_name}'::regclass"
    )
  end

  def view_comment(view_name)
    @conn.select_value(
      "SELECT obj_description('#{schema_name}.#{view_name}'::regclass, 'pg_class')"
    )
  end

  def view_column_comment(view_name, column_name)
    @conn.select_value(
      "SELECT col_description('#{schema_name}.#{view_name}'::regclass, attnum) " \
      "FROM pg_attribute WHERE attrelid = '#{schema_name}.#{view_name}'::regclass " \
      "AND attname = #{ActiveRecord::Base.connection.quote(column_name)}"
    )
  end

  def view_reloptions(view_name)
    @conn.select_value(
      "SELECT reloptions::text FROM pg_class WHERE oid = '#{schema_name}.#{view_name}'::regclass"
    )
  end

  def view_options(view_sql, view_skip_updates: false)
    <<~YAML
      _configurations:
        view_sql: |
          #{view_sql.gsub("\n", "\n          ")}
        view_skip_updates: #{view_skip_updates}
    YAML
  end

  # Saves changes to a definition so that its migration is regenerated and run
  def save_definition!(definition, **attributes)
    definition.instance_variable_set(:@ran_migration, false)
    definition.instance_variable_set(:@migration_generator, nil)
    definition.current_admin = @admin
    definition.update!(**attributes)
    definition.update_tracker_events
  end

  def migration_generator_for_view(table_name)
    generator = Object.new.extend(ActiveRecord::Migration::AppGenerator)
    schema = schema_name
    connection = @conn
    generator.define_singleton_method(:schema) { schema }
    generator.define_singleton_method(:table_name) { table_name }
    generator.define_singleton_method(:connection) { connection }
    generator.define_singleton_method(:updating?) { false }
    generator
  end

  # Names of the views this spec tracks that currently exist in the schema
  def views_present
    @conn.select_values(
      "select table_name from information_schema.views where table_schema = '#{schema_name}' " \
      "and table_name in ('dep_view_alphas', 'dep_view_betas', '#{custom_view_name}')"
    ).sort
  end

  def create_view_model(table_name, view_sql, view_skip_updates: false)
    dm = DynamicModel.create!(
      current_admin: @admin,
      name: table_name.humanize.downcase,
      table_name:,
      category: :test,
      schema_name:,
      primary_key_name: :id,
      foreign_key_name: :master_id,
      options: view_options(view_sql, view_skip_updates:)
    )
    dm.current_admin = @admin
    dm.update_tracker_events
    dm
  end

  # Removes objects left by a previous run. Disabling a definition does not reliably drop its view.
  def clean_up_test_objects
    %w[
      dep_view_custom_alphas
      dep_view_ordering_alphas
      dep_view_ordering_zetas
      dep_view_trigger_alphas
      dep_view_granted_alphas
      dep_view_rule_alphas
      dep_view_bases_from_al_activity_log
      dep_view_activity_log_dependents
      dep_view_refused_granted_alphas
      dep_view_direct_grant_alphas
      al_dep_view_master_bases_from_al_activity_log
    ].each do |view_name|
      @conn.execute("DROP VIEW IF EXISTS #{schema_name}.#{view_name} CASCADE")
    end
    @conn.execute("DROP MATERIALIZED VIEW IF EXISTS #{schema_name}.dep_view_materialized_alphas CASCADE")
    DynamicModel.active.where(
      table_name: %w[
        dep_view_bases
        dep_view_alphas
        dep_view_betas
        dep_view_ordering_alphas
        dep_view_ordering_zetas
        dep_view_refused_bases
        dep_view_refused_alphas
        dep_view_direct_grant_bases
        dep_view_direct_grant_alphas
        activity_log_dep_view_master_bases
      ]
    ).find_each do |dm|
      dm.disable!(@admin)
    end
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.#{custom_view_name} CASCADE")
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.dep_view_betas CASCADE")
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.dep_view_alphas CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_basis_history CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_bases CASCADE")
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.dep_view_refused_alphas CASCADE")
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.dep_view_direct_grant_alphas CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_refused_basis_history CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_refused_bases CASCADE")
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.dep_view_bases_from_al_activity_log CASCADE")
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.al_dep_view_master_bases_from_al_activity_log CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_direct_grant_basis_history CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_direct_grant_bases CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.activity_log_dep_view_master_basis_history CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.activity_log_dep_view_master_bases CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.al_dep_view_master_reference_metadata CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_al_reference_metadata CASCADE")
  end

  before :all do
    change_setting('AllowDynamicMigrations', true)
    create_admin
    @conn = ActiveRecord::Base.connection
    @fpa_user_exists = @conn.select_value("SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'fpa_user')")
    @create_error = nil
    clean_up_test_objects

    begin
      # Table-backed dynamic model with one field, and a view-backed dynamic model over it
      @base = DynamicModel.create!(
        current_admin: @admin,
        name: 'dep views base',
        table_name: 'dep_view_bases',
        category: :test,
        schema_name:,
        primary_key_name: :id,
        foreign_key_name: :master_id,
        field_list: 'name'
      )
      @base.current_admin = @admin
      @base.update_tracker_events

      @ordering_parent = create_view_model(
        'dep_view_ordering_zetas',
        "select id, master_id, name from #{schema_name}.dep_view_bases"
      )
      @ordering_child = create_view_model(
        'dep_view_ordering_alphas',
        "select base.id, base.master_id, base.name from #{schema_name}.dep_view_bases base " \
        "join #{schema_name}.dep_view_ordering_zetas parent using (id)"
      )

      # Use an activity-log-style source name to exercise reference refresh when
      # adding only the master reference column, with no configured-field changes.
      @master_reference_base = DynamicModel.create!(
        current_admin: @admin,
        name: 'activity log master reference base',
        table_name: 'activity_log_dep_view_master_bases',
        category: :test,
        schema_name:,
        primary_key_name: :id,
        foreign_key_name: nil,
        field_list: 'name'
      )
      @master_reference_base.current_admin = @admin
      @master_reference_base.update_tracker_events
      @conn.execute(
        "CREATE TABLE #{schema_name}.al_dep_view_master_reference_metadata (id integer, name text)"
      )
      @conn.execute(<<~SQL.squish)
        CREATE VIEW #{schema_name}.al_dep_view_master_bases_from_al_activity_log AS
        SELECT dest.id,
               dest.name,
               metadata.id AS metadata_id,
               metadata.name AS metadata_name,
               'activity-log-reference'::text AS reference_marker
        FROM #{schema_name}.activity_log_dep_view_master_bases dest
        JOIN #{schema_name}.al_dep_view_master_reference_metadata metadata ON false
      SQL
      save_definition!(@master_reference_base, foreign_key_name: 'master_id')
      @master_reference_view_has_master_id_after_add = @conn.select_value(
        'SELECT EXISTS (SELECT 1 FROM information_schema.columns ' \
        "WHERE table_schema = '#{schema_name}' " \
        "AND table_name = 'al_dep_view_master_bases_from_al_activity_log' " \
        "AND column_name = 'master_id')"
      )

      @alphas = create_view_model('dep_view_alphas',
                                  "select id, master_id, name from #{schema_name}.dep_view_bases")
      @views_before_field_change = views_present

      # Model the naming and dependent structure of an activity-log reference view.
      @conn.execute(
        "CREATE TABLE #{schema_name}.dep_view_al_reference_metadata " \
        '(id integer, master_id integer, name text)'
      )
      @conn.execute(<<~SQL.squish)
        CREATE VIEW #{schema_name}.dep_view_bases_from_al_activity_log AS
        SELECT dest.id,
               dest.master_id,
               dest.name,
               metadata.id AS metadata_id,
               metadata.name AS metadata_name,
               'activity-log-reference'::text AS reference_marker
        FROM #{schema_name}.dep_view_bases dest
        JOIN #{schema_name}.dep_view_al_reference_metadata metadata ON false
      SQL
      @conn.execute(<<~SQL.squish)
        CREATE VIEW #{schema_name}.dep_view_activity_log_dependents AS
        SELECT id, reference_marker
        FROM #{schema_name}.dep_view_bases_from_al_activity_log
      SQL
      @al_dependent_definition_before_field_change = view_definition('dep_view_activity_log_dependents')

      # Saving the table-backed model with an added field (drops and recreates views referencing the table)
      save_definition!(@base, field_list: 'name extra')
      @views_after_field_change = views_present
      @ordering_parent_exists_after_field_change = view_exists?('dep_view_ordering_zetas')
      @ordering_child_exists_after_field_change = view_exists?('dep_view_ordering_alphas')
      @ordering_parent_definition_after_field_change = view_definition('dep_view_ordering_zetas')
      @ordering_child_definition_after_field_change = view_definition('dep_view_ordering_alphas')
      @al_reference_view_exists_after_field_change = view_exists?('dep_view_bases_from_al_activity_log')
      @al_reference_view_definition_after_field_change = view_definition('dep_view_bases_from_al_activity_log')
      @al_reference_view_has_extra_after_field_change = @conn.select_value(
        'SELECT EXISTS (SELECT 1 FROM information_schema.columns ' \
        "WHERE table_schema = '#{schema_name}' AND table_name = 'dep_view_bases_from_al_activity_log' " \
        "AND column_name = 'extra')"
      )
      @al_dependent_exists_after_field_change = view_exists?('dep_view_activity_log_dependents')
      @al_dependent_definition_after_field_change = view_definition('dep_view_activity_log_dependents')

      # Add views that depend on the view-backed model: one dynamic, one custom (outside ReStructure)
      @betas = create_view_model(
        'dep_view_betas',
        "select id, name from #{schema_name}.dep_view_alphas",
        view_skip_updates: true
      )
      @conn.execute(
        "CREATE VIEW #{schema_name}.#{custom_view_name} WITH (security_barrier = true) " \
        "AS SELECT id FROM #{schema_name}.dep_view_alphas"
      )
      @conn.execute(
        "COMMENT ON VIEW #{schema_name}.#{custom_view_name} IS " \
        "#{@conn.quote("custom dependent's comment")}"
      )
      @conn.execute(
        "COMMENT ON COLUMN #{schema_name}.#{custom_view_name}.id IS " \
        "#{@conn.quote("identifier's comment")}"
      )
      @views_before_view_sql_change = views_present
      @custom_view_definition_before_view_sql_change = view_definition(custom_view_name)
      @custom_view_acl_before_view_sql_change = view_acl(custom_view_name)
      @custom_view_reloptions_before_view_sql_change = view_reloptions(custom_view_name)
      @custom_view_comment_before_view_sql_change = view_comment(custom_view_name)
      @custom_view_column_comment_before_view_sql_change = view_column_comment(custom_view_name, 'id')
      @beta_view_definition_before_view_sql_change = view_definition('dep_view_betas')

      # Saving the view-backed model with changed view_sql, which others depend on
      save_definition!(@alphas,
                       options: view_options("select id, master_id, name, 'changed' as flag " \
                                             "from #{schema_name}.dep_view_bases"))
      @views_after_view_sql_change = views_present
      @custom_view_definition_after_view_sql_change = view_definition(custom_view_name)
      @beta_view_definition_after_view_sql_change = view_definition('dep_view_betas')
      @beta_skip_updates_trigger_after_view_sql_change = trigger_exists?('dep_view_betas')
      @custom_view_reloptions_after_view_sql_change = view_reloptions(custom_view_name)
      @custom_view_comment_after_view_sql_change = view_comment(custom_view_name)
      @custom_view_column_comment_after_view_sql_change = view_column_comment(custom_view_name, 'id')

      # A materialized view is not recreated automatically, so replacing its parent must be refused.
      @conn.execute(
        "CREATE MATERIALIZED VIEW #{schema_name}.dep_view_materialized_alphas AS " \
        "SELECT id FROM #{schema_name}.dep_view_alphas"
      )
      @materialized_view_definition_before_refusal = view_definition('dep_view_materialized_alphas')
      begin
        save_definition!(@alphas,
                         options: view_options("select id, master_id, name, 'materialized-change' as flag " \
                                               "from #{schema_name}.dep_view_bases"))
      rescue StandardError => e
        @materialized_view_refusal_error = e
      end
      @alphas.reload
      @materialized_view_exists_after_refusal = view_exists?('dep_view_materialized_alphas')
      @materialized_view_definition_after_refusal = view_definition('dep_view_materialized_alphas')
      @conn.execute("DROP MATERIALIZED VIEW IF EXISTS #{schema_name}.dep_view_materialized_alphas")

      # A non-default rewrite rule on a dependent view is DBA-managed and must block replacement.
      @conn.execute(
        "CREATE VIEW #{schema_name}.dep_view_rule_alphas AS " \
        "SELECT id FROM #{schema_name}.dep_view_alphas"
      )
      @conn.execute(
        'CREATE RULE dep_view_rule_alphas_insert AS ON INSERT ' \
        "TO #{schema_name}.dep_view_rule_alphas DO INSTEAD NOTHING"
      )
      begin
        save_definition!(@alphas,
                         options: view_options("select id, master_id, name, 'rule-change' as flag " \
                                               "from #{schema_name}.dep_view_bases"))
      rescue StandardError => e
        @rule_refusal_error = e
      end
      @alphas.reload
      @rule_dependent_exists_after_refusal = view_exists?('dep_view_rule_alphas')
      @rule_dependent_definition_after_refusal = view_definition('dep_view_rule_alphas')
      @conn.execute("DROP VIEW IF EXISTS #{schema_name}.dep_view_rule_alphas CASCADE")

      # A non-ReStructure trigger on a dependent view must prevent replacement of its parent view.
      @conn.execute(
        "create view #{schema_name}.dep_view_trigger_alphas as " \
        "select id from #{schema_name}.dep_view_alphas"
      )
      @conn.execute(
        "create trigger dep_view_external_trig instead of insert on #{schema_name}.dep_view_trigger_alphas " \
        'for each row execute function ml_app.view_skip_updates()'
      )
      @view_definition_before_trigger_refusal = view_definition('dep_view_alphas')
      begin
        save_definition!(@alphas,
                         options: view_options("select id, master_id, name, 'trigger-change' as flag " \
                                               "from #{schema_name}.dep_view_bases"))
      rescue StandardError => e
        @trigger_refusal_error = e
      end
      @alphas.reload
      @view_definition_after_trigger_refusal = view_definition('dep_view_alphas')
      @trigger_dependent_exists_after_refusal = view_exists?('dep_view_trigger_alphas')

      @conn.execute("drop view if exists #{schema_name}.dep_view_trigger_alphas CASCADE")

      # Explicitly granted privileges are DBA-managed and must not be silently lost.
      if @fpa_user_exists
        @conn.execute(
          "create view #{schema_name}.dep_view_granted_alphas as " \
          "select id from #{schema_name}.dep_view_alphas"
        )
        @conn.execute("grant select on #{schema_name}.dep_view_granted_alphas to fpa_user")
        @view_definition_before_grant_refusal = view_definition('dep_view_alphas')
        begin
          save_definition!(@alphas,
                           options: view_options("select id, master_id, name, 'grant-change' as flag " \
                                                 "from #{schema_name}.dep_view_bases"))
        rescue StandardError => e
          @grant_refusal_error = e
        end
        @alphas.reload
        @view_definition_after_grant_refusal = view_definition('dep_view_alphas')
        @granted_dependent_exists_after_refusal = view_exists?('dep_view_granted_alphas')
        @granted_dependent_acl_after_refusal = view_acl('dep_view_granted_alphas')
        @conn.execute("drop view if exists #{schema_name}.dep_view_granted_alphas CASCADE")
      end

      @custom_view_definition_before_field_change = view_definition(custom_view_name)
      @beta_view_definition_before_field_change = view_definition('dep_view_betas')
      @conn.execute(
        "COMMENT ON COLUMN #{schema_name}.dep_view_bases_from_al_activity_log.extra IS " \
        "#{@conn.quote('removed column comment')}"
      )
      @conn.execute(
        "COMMENT ON COLUMN #{schema_name}.dep_view_bases_from_al_activity_log.name IS " \
        "#{@conn.quote('retained column comment')}"
      )
      begin
        save_definition!(@base, field_list: 'name')
      rescue StandardError => e
        @field_change_error = e
      end
      @views_after_transitive_field_change = views_present
      @custom_view_definition_after_field_change = view_definition(custom_view_name)
      @beta_view_definition_after_field_change = view_definition('dep_view_betas')
      @beta_skip_updates_trigger_after_field_change = trigger_exists?('dep_view_betas')
      @custom_view_reloptions_after_field_change = view_reloptions(custom_view_name)
      @custom_view_comment_after_field_change = view_comment(custom_view_name)
      @custom_view_column_comment_after_field_change = view_column_comment(custom_view_name, 'id')
      @al_reference_extra_column_comment_after_removal =
        view_column_comment('dep_view_bases_from_al_activity_log', 'extra')
      @al_reference_name_column_comment_after_removal =
        view_column_comment('dep_view_bases_from_al_activity_log', 'name')

      @field_refusal_base = DynamicModel.create!(
        current_admin: @admin,
        name: 'dep view refused base',
        table_name: 'dep_view_refused_bases',
        category: :test,
        schema_name:,
        primary_key_name: :id,
        foreign_key_name: :master_id,
        field_list: 'name'
      )
      @field_refusal_base.current_admin = @admin
      @field_refusal_base.update_tracker_events
      create_view_model(
        'dep_view_refused_alphas',
        "select id, master_id, name from #{schema_name}.dep_view_refused_bases"
      )
      @conn.execute(
        "create view #{schema_name}.dep_view_refused_granted_alphas as " \
        "select id from #{schema_name}.dep_view_refused_bases"
      )
      @conn.execute("grant select on #{schema_name}.dep_view_refused_granted_alphas to fpa_user") if @fpa_user_exists
      begin
        save_definition!(@field_refusal_base, field_list: 'name extra')
      rescue StandardError => e
        @field_addition_error = e
      end
      @field_refusal_base.reload
      @field_refusal_extra_column_exists = @conn.select_value(
        'SELECT EXISTS (SELECT 1 FROM information_schema.columns ' \
        "WHERE table_schema = '#{schema_name}' AND table_name = 'dep_view_refused_bases' " \
        "AND column_name = 'extra')"
      )
      @field_refusal_granted_dependent_exists = view_exists?('dep_view_refused_granted_alphas')
      @field_refusal_granted_dependent_acl = view_acl('dep_view_refused_granted_alphas')
      if @fpa_user_exists
        @conn.execute("DROP VIEW #{schema_name}.dep_view_refused_granted_alphas")
        save_definition!(@field_refusal_base, field_list: 'name extra')
        @conn.execute(
          "create view #{schema_name}.dep_view_refused_granted_alphas as " \
          "select id from #{schema_name}.dep_view_refused_bases"
        )
        @conn.execute("grant select on #{schema_name}.dep_view_refused_granted_alphas to fpa_user")
        begin
          save_definition!(@field_refusal_base, field_list: 'name')
        rescue StandardError => e
          @field_removal_grant_refusal_error = e
        end
        @field_refusal_base.reload
        @field_refusal_extra_column_exists_after_removal = @conn.select_value(
          'SELECT EXISTS (SELECT 1 FROM information_schema.columns ' \
          "WHERE table_schema = '#{schema_name}' AND table_name = 'dep_view_refused_bases' " \
          "AND column_name = 'extra')"
        )
        @field_refusal_granted_dependent_exists_after_removal = view_exists?('dep_view_refused_granted_alphas')
        @field_refusal_granted_dependent_acl_after_removal = view_acl('dep_view_refused_granted_alphas')
      end

      @direct_grant_base = DynamicModel.create!(
        current_admin: @admin,
        name: 'dep view direct grant base',
        table_name: 'dep_view_direct_grant_bases',
        category: :test,
        schema_name:,
        primary_key_name: :id,
        foreign_key_name: :master_id,
        field_list: 'name'
      )
      @direct_grant_base.current_admin = @admin
      @direct_grant_base.update_tracker_events
      @direct_grant_view = create_view_model(
        'dep_view_direct_grant_alphas',
        "select id, master_id, name from #{schema_name}.dep_view_direct_grant_bases"
      )
      @conn.execute("GRANT SELECT ON #{schema_name}.dep_view_direct_grant_alphas TO fpa_user") if @fpa_user_exists
      begin
        save_definition!(@direct_grant_base, field_list: 'name extra')
      rescue StandardError => e
        @direct_grant_field_addition_error = e
      end
      @direct_grant_view.reload
      @direct_grant_extra_column_exists = @conn.select_value(
        'SELECT EXISTS (SELECT 1 FROM information_schema.columns ' \
        "WHERE table_schema = '#{schema_name}' AND table_name = 'dep_view_direct_grant_bases' " \
        "AND column_name = 'extra')"
      )
      @direct_grant_view_exists = view_exists?('dep_view_direct_grant_alphas')
      @direct_grant_view_acl = view_acl('dep_view_direct_grant_alphas')
      if @fpa_user_exists
        @direct_grant_view_definition_before_sql_change = view_definition('dep_view_direct_grant_alphas')
        begin
          save_definition!(
            @direct_grant_view,
            options: view_options("select id, master_id, name, 'grant-change' as flag " \
                                  "from #{schema_name}.dep_view_direct_grant_bases")
          )
        rescue StandardError => e
          @direct_grant_view_sql_refusal_error = e
        end
        @direct_grant_base.reload
        @direct_grant_view_definition_after_sql_change = view_definition('dep_view_direct_grant_alphas')
        @direct_grant_view_acl_after_sql_change = view_acl('dep_view_direct_grant_alphas')
      end
    rescue StandardError => e
      @create_error = e
    end
  end

  after :all do
    clean_up_test_objects
    change_setting('AllowDynamicMigrations', false)
  end

  before :each do
    raise "Dynamic model setup failed: #{@create_error}" if @create_error
  end

  it 'recreates the dependent dynamic view when a field is added to the table it reads from' do
    expect(@views_before_field_change).to include('dep_view_alphas')
    expect(@views_after_field_change).to include('dep_view_alphas')
  end

  it 'recreates directly dependent views in dependency order when a field is added' do
    expect(@ordering_parent_exists_after_field_change).to be true
    expect(@ordering_child_exists_after_field_change).to be true
    expect(@ordering_parent_definition_after_field_change).to include('dep_view_bases')
    expect(@ordering_child_definition_after_field_change).to include('dep_view_ordering_zetas')
  end

  it 'recreates an activity-log reference before its custom dependent when fields change' do
    expect(@al_reference_view_exists_after_field_change).to be true
    expect(@al_reference_view_has_extra_after_field_change).to be true
    expect(@al_reference_view_definition_after_field_change).to include('extra')
    expect(@al_dependent_exists_after_field_change).to be true
    expect(@al_dependent_definition_after_field_change).to eq(@al_dependent_definition_before_field_change)
  end

  it 'refreshes activity-log references when only the master reference column is added' do
    expect(@master_reference_view_has_master_id_after_add).to be true
  end

  it 'keeps the dependent dynamic view when the view_sql of the view it depends on changes' do
    expect(@views_before_view_sql_change).to include('dep_view_betas')
    expect(@views_after_view_sql_change).to include('dep_view_betas')
  end

  it 'keeps the custom view when the view_sql of the view it depends on changes' do
    expect(@views_before_view_sql_change).to include(custom_view_name)
    expect(@views_after_view_sql_change).to include(custom_view_name)
  end

  it 'recreates the custom view with the same definition after its parent view changes' do
    expect(@custom_view_acl_before_view_sql_change).to be_nil
    expect(@custom_view_definition_after_view_sql_change).to eq(@custom_view_definition_before_view_sql_change)
    expect(@beta_view_definition_after_view_sql_change).to eq(@beta_view_definition_before_view_sql_change)
    expect(@beta_skip_updates_trigger_after_view_sql_change).to be true
  end

  it 'preserves dependent view options and comments when its parent view changes' do
    expect(@custom_view_reloptions_before_view_sql_change).to include('security_barrier=true')
    expect(@custom_view_reloptions_after_view_sql_change).to eq(@custom_view_reloptions_before_view_sql_change)
    expect(@custom_view_comment_after_view_sql_change).to eq(@custom_view_comment_before_view_sql_change)
    expect(@custom_view_column_comment_after_view_sql_change).to eq(@custom_view_column_comment_before_view_sql_change)
  end

  it 'refuses to replace a view with a dependent materialized view' do
    expect(@materialized_view_refusal_error).to be_present
    expect(@materialized_view_refusal_error.message).to include('dep_view_materialized_alphas')
    expect(@materialized_view_refusal_error.message).to include('materialized view')
    expect(@materialized_view_exists_after_refusal).to be true
    expect(@materialized_view_definition_after_refusal).to eq(@materialized_view_definition_before_refusal)
  end

  it 'refuses to replace a view when a dependent view has a non-default rule' do
    expect(@rule_refusal_error).to be_present
    expect(@rule_refusal_error.message).to include('dep_view_rule_alphas')
    expect(@rule_refusal_error.message).to match(/rule/i)
    expect(@rule_dependent_exists_after_refusal).to be true
    expect(@rule_dependent_definition_after_refusal).to include('dep_view_alphas')
  end

  it 'refuses to replace a view when a dependent view has a non-ReStructure trigger' do
    expect(@trigger_refusal_error).to be_present
    expect(@trigger_refusal_error.message).to include('dep_view_trigger_alphas')
    expect(@trigger_refusal_error.message).to match(/trigger/i)
    expect(@trigger_dependent_exists_after_refusal).to be true
    expect(@view_definition_after_trigger_refusal).to eq(@view_definition_before_trigger_refusal)
  end

  it 'refuses to replace a view when a dependent view has explicit privileges' do
    skip 'PostgreSQL role fpa_user is not present; grant preservation cannot be tested' unless @fpa_user_exists

    expect(@grant_refusal_error).to be_present
    expect(@grant_refusal_error.message).to include('dep_view_granted_alphas')
    expect(@grant_refusal_error.message).to match(/privilege|grant/i)
    expect(@granted_dependent_exists_after_refusal).to be true
    expect(@granted_dependent_acl_after_refusal).to include('fpa_user')
    expect(@view_definition_after_grant_refusal).to eq(@view_definition_before_grant_refusal)
  end

  it 'recreates transitive dependents when a field changes on their source table' do
    expect(@field_change_error).to be_nil
    expect(@views_after_transitive_field_change).to include('dep_view_alphas', 'dep_view_betas', custom_view_name)
    expect(@custom_view_definition_after_field_change).to eq(@custom_view_definition_before_field_change)
    expect(@beta_view_definition_after_field_change).to eq(@beta_view_definition_before_field_change)
    expect(@beta_skip_updates_trigger_after_field_change).to be true
    expect(@custom_view_reloptions_after_field_change).to eq(@custom_view_reloptions_before_view_sql_change)
    expect(@custom_view_comment_after_field_change).to eq(@custom_view_comment_before_view_sql_change)
    expect(@custom_view_column_comment_after_field_change).to eq(@custom_view_column_comment_before_view_sql_change)
  end

  it 'skips comments for removed columns when recreating an activity-log reference' do
    expect(@field_change_error).to be_nil
    expect(@al_reference_extra_column_comment_after_removal).to be_nil
    expect(@al_reference_name_column_comment_after_removal).to eq('retained column comment')
  end

  it 'refuses a field addition without disturbing a granted view' do
    skip 'PostgreSQL role fpa_user is not present; grant preservation cannot be tested' unless @fpa_user_exists

    expect(@field_addition_error).to be_present
    expect(@field_addition_error.message).to include('dep_view_refused_granted_alphas')
    expect(@field_addition_error.message).to match(/privilege|grant/i)
    expect(@field_refusal_extra_column_exists).to be false
    expect(@field_refusal_granted_dependent_exists).to be true
    expect(@field_refusal_granted_dependent_acl).to include('fpa_user')
  end

  it 'refuses a field addition when a direct dynamic view has explicit privileges' do
    skip 'PostgreSQL role fpa_user is not present; grant refusal cannot be tested' unless @fpa_user_exists

    expect(@direct_grant_field_addition_error).to be_present
    expect(@direct_grant_field_addition_error.message).to include('dep_view_direct_grant_alphas')
    expect(@direct_grant_field_addition_error.message).to match(/privilege|grant/i)
    expect(@direct_grant_extra_column_exists).to be false
    expect(@direct_grant_view_exists).to be true
    expect(@direct_grant_view_acl).to include('fpa_user')
  end

  it 'refuses a field removal when a dependent view has explicit privileges' do
    skip 'PostgreSQL role fpa_user is not present; grant refusal cannot be tested' unless @fpa_user_exists

    expect(@field_removal_grant_refusal_error).to be_present
    expect(@field_removal_grant_refusal_error.message).to include('dep_view_refused_granted_alphas')
    expect(@field_refusal_extra_column_exists_after_removal).to be true
    expect(@field_refusal_granted_dependent_exists_after_removal).to be true
    expect(@field_refusal_granted_dependent_acl_after_removal).to include('fpa_user')
  end

  it 'refuses to replace a dynamic view with explicit privileges' do
    skip 'PostgreSQL role fpa_user is not present; grant refusal cannot be tested' unless @fpa_user_exists

    expect(@direct_grant_view_sql_refusal_error).to be_present
    expect(@direct_grant_view_sql_refusal_error.message).to include('dep_view_direct_grant_alphas')
    expect(@direct_grant_view_sql_refusal_error.message).to match(/privilege|grant/i)
    expect(@direct_grant_view_definition_after_sql_change).to eq(@direct_grant_view_definition_before_sql_change)
    expect(@direct_grant_view_acl_after_sql_change).to include('fpa_user')
  end

  it 'refuses to drop a dynamic view with dependent views during rollback' do
    @conn.execute("CREATE TABLE #{schema_name}.dep_view_rollback_bases (id integer)")
    @conn.execute(
      "CREATE VIEW #{schema_name}.dep_view_rollback_alphas AS " \
      "SELECT id FROM #{schema_name}.dep_view_rollback_bases"
    )
    @conn.execute(
      "CREATE VIEW #{schema_name}.dep_view_rollback_dependents AS " \
      "SELECT id FROM #{schema_name}.dep_view_rollback_alphas"
    )

    expect do
      @conn.execute(
        migration_generator_for_view('dep_view_rollback_alphas').send(:reverse_dynamic_model_view_sql)
      )
    end.to raise_error(/dep_view_rollback_dependents/)
    expect(view_exists?('dep_view_rollback_alphas')).to be true
    expect(view_exists?('dep_view_rollback_dependents')).to be true
  ensure
    @conn.execute("DROP VIEW IF EXISTS #{schema_name}.dep_view_rollback_alphas CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_rollback_bases CASCADE")
  end
end
