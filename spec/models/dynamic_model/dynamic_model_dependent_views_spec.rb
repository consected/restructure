# frozen_string_literal: true

require 'rails_helper'

# Verifies dependent dynamic and custom views survive `view_sql` and field changes with unchanged
# definitions, including transitive dependents recreated for a field change.
# Saves are refused without removing dependents when they have non-ReStructure triggers or explicit
# grants, including a field change refused for grants.
# The grant examples expect the role `fpa_user` to exist in the test database.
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
      dep_view_trigger_alphas
      dep_view_granted_alphas
      dep_view_refused_granted_alphas
    ].each do |view_name|
      @conn.execute("DROP VIEW IF EXISTS #{schema_name}.#{view_name} CASCADE")
    end
    DynamicModel.active.where(
      table_name: %w[
        dep_view_bases
        dep_view_alphas
        dep_view_betas
        dep_view_refused_bases
        dep_view_refused_alphas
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
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_refused_basis_history CASCADE")
    @conn.execute("DROP TABLE IF EXISTS #{schema_name}.dep_view_refused_bases CASCADE")
  end

  before :all do
    change_setting('AllowDynamicMigrations', true)
    create_admin
    @conn = ActiveRecord::Base.connection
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

      @alphas = create_view_model('dep_view_alphas',
                                  "select id, master_id, name from #{schema_name}.dep_view_bases")
      @views_before_field_change = views_present

      # Saving the table-backed model with an added field (drops and recreates views referencing the table)
      save_definition!(@base, field_list: 'name extra')
      @views_after_field_change = views_present

      # Add views that depend on the view-backed model: one dynamic, one custom (outside ReStructure)
      @betas = create_view_model(
        'dep_view_betas',
        "select id, name from #{schema_name}.dep_view_alphas",
        view_skip_updates: true
      )
      @conn.execute("create view #{schema_name}.#{custom_view_name} as select id from #{schema_name}.dep_view_alphas")
      @views_before_view_sql_change = views_present
      @custom_view_definition_before_view_sql_change = view_definition(custom_view_name)
      @custom_view_acl_before_view_sql_change = view_acl(custom_view_name)
      @beta_view_definition_before_view_sql_change = view_definition('dep_view_betas')

      # Saving the view-backed model with changed view_sql, which others depend on
      save_definition!(@alphas,
                       options: view_options("select id, master_id, name, 'changed' as flag " \
                                             "from #{schema_name}.dep_view_bases"))
      @views_after_view_sql_change = views_present
      @custom_view_definition_after_view_sql_change = view_definition(custom_view_name)
      @beta_view_definition_after_view_sql_change = view_definition('dep_view_betas')
      @beta_skip_updates_trigger_after_view_sql_change = trigger_exists?('dep_view_betas')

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

      @custom_view_definition_before_field_change = view_definition(custom_view_name)
      @beta_view_definition_before_field_change = view_definition('dep_view_betas')
      begin
        save_definition!(@base, field_list: 'name extra another_extra')
      rescue StandardError => e
        @field_change_error = e
      end
      @views_after_transitive_field_change = views_present
      @custom_view_definition_after_field_change = view_definition(custom_view_name)
      @beta_view_definition_after_field_change = view_definition('dep_view_betas')
      @beta_skip_updates_trigger_after_field_change = trigger_exists?('dep_view_betas')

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
        "select id from #{schema_name}.dep_view_refused_alphas"
      )
      @conn.execute("grant select on #{schema_name}.dep_view_refused_granted_alphas to fpa_user")
      begin
        save_definition!(@field_refusal_base, field_list: 'name extra')
      rescue StandardError => e
        @field_change_grant_refusal_error = e
      end
      @field_refusal_base.reload
      @field_refusal_extra_column_exists = @conn.select_value(
        'SELECT EXISTS (SELECT 1 FROM information_schema.columns ' \
        "WHERE table_schema = '#{schema_name}' AND table_name = 'dep_view_refused_bases' " \
        "AND column_name = 'extra')"
      )
      @field_refusal_granted_dependent_exists = view_exists?('dep_view_refused_granted_alphas')
      @field_refusal_granted_dependent_acl = view_acl('dep_view_refused_granted_alphas')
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

  it 'refuses to replace a view when a dependent view has a non-ReStructure trigger' do
    expect(@trigger_refusal_error).to be_present
    expect(@trigger_refusal_error.message).to include('dep_view_trigger_alphas')
    expect(@trigger_refusal_error.message).to match(/trigger/i)
    expect(@trigger_dependent_exists_after_refusal).to be true
    expect(@view_definition_after_trigger_refusal).to eq(@view_definition_before_trigger_refusal)
  end

  it 'refuses to replace a view when a dependent view has explicit privileges' do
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
  end

  it 'refuses a field change when a dependent view has explicit privileges' do
    expect(@field_change_grant_refusal_error).to be_present
    expect(@field_change_grant_refusal_error.message).to include('dep_view_refused_granted_alphas')
    expect(@field_refusal_extra_column_exists).to be false
    expect(@field_refusal_granted_dependent_exists).to be true
    expect(@field_refusal_granted_dependent_acl).to include('fpa_user')
  end
end
