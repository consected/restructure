# frozen_string_literal: true

# Purpose: Dynamic definition identifiers and configured fields must be safe to
# use in generated Ruby migrations and SQL, without silently rewriting saved values.
require 'rails_helper'

RSpec.describe 'Dynamic definition name validation', type: :model do
  include ModelSupport

  before do
    create_admin
  end

  def dynamic_model_definition(table_name: 'valid_tables', schema_name: 'dynamic_test', field_list: '')
    DynamicModel.new(
      current_admin: @admin,
      name: 'Validation Test',
      table_name:,
      schema_name:,
      category: :test,
      field_list:,
      disabled: true
    )
  end

  def activity_log_definition(name: 'valid_activity_log', table_name: nil, field_list: '', blank_log_field_list: '',
                              disabled: true)
    definition = ActivityLog.new(
      current_admin: @admin,
      name:,
      item_type: 'player_contact',
      action_when_attribute: 'created_at',
      schema_name: 'dynamic_test',
      field_list:,
      blank_log_field_list:,
      disabled:
    )
    allow(definition).to receive(:generate_table_name).and_return(table_name) if table_name
    allow(definition).to receive(:item_type_exists).and_return(true)
    allow(definition).to receive(:check_item_type_and_rec_type).and_return(true)
    definition
  end

  def external_identifier_definition(name: 'valid_external_identifiers',
                                     external_id_attribute: 'valid_external_id', extra_fields: '')
    ExternalIdentifier.new(
      current_admin: @admin,
      name:,
      label: 'Validation Test',
      external_id_attribute:,
      extra_fields:,
      min_id: 1,
      max_id: 100,
      disabled: true
    )
  end

  def prepare_disabled_definition(definition)
    allow(definition).to receive(:option_configs).and_return([])
    allow(definition).to receive(:handle_config_triggers)
    allow(definition).to receive(:reset_active_model_configurations!)
    allow(definition).to receive(:other_regenerate_actions)
    allow(definition).to receive(:handle_disabled)
    allow(definition).to receive(:reload_routes_after_definition_change)
    allow(definition).to receive(:setup_data_dictionary) if definition.respond_to?(:setup_data_dictionary)
    allow(definition).to receive(:handle_placeholder_fields) if definition.respond_to?(:handle_placeholder_fields)
    allow(definition).to receive(:generate_usage_reports) if definition.respond_to?(:generate_usage_reports)
    allow(definition).to receive(:implementation_table_tests) if definition.respond_to?(:implementation_table_tests)
    definition
  end

  def expect_name_format_error(definition, attribute, value)
    expect(definition).not_to be_valid
    expect(definition.errors[attribute]).to include(
      "must only include lowercase letters, numbers and underscores, starting with a letter: #{value}"
    )
  end

  describe 'table names' do
    let(:invalid_names) do
      ['Invalid_table', 'invalid-table', 'invalid table', "invalid'table", '1invalid_table', 'invalid]table']
    end

    it 'rejects a blank dynamic model table name' do
      definition = dynamic_model_definition(table_name: '')

      expect(definition).not_to be_valid
      expect(definition.errors[:table_name]).to include("can't be blank")
    end

    it 'rejects a blank activity log table name' do
      definition = activity_log_definition(table_name: '')

      expect(definition).not_to be_valid
      expect(definition.errors[:table_name]).to include("can't be blank")
    end

    it 'rejects a blank external identifier name, which is its table name' do
      definition = external_identifier_definition(name: '')

      expect(definition).not_to be_valid
      expect(definition.errors[:name]).to include("can't be blank")
    end

    it 'rejects invalid dynamic model table names' do
      invalid_names.each do |invalid_name|
        expect_name_format_error(dynamic_model_definition(table_name: invalid_name), :table_name, invalid_name)
      end
    end

    it 'rejects invalid activity log table names' do
      invalid_names.each do |invalid_name|
        expect_name_format_error(activity_log_definition(table_name: invalid_name), :table_name, invalid_name)
      end
    end

    it 'rejects invalid external identifier table names' do
      invalid_names.each do |invalid_name|
        expect_name_format_error(external_identifier_definition(name: invalid_name), :name, invalid_name)
      end
    end
  end

  describe 'definition names and schemas' do
    it 'keeps the existing digit-after-underscore restriction for activity log names' do
      definition = activity_log_definition(name: 'activity_log_1')

      expect(definition).not_to be_valid
      expect(definition.errors[:name]).to include('must not contain numbers preceded by an underscore.')
    end

    it 'rejects invalid schema names' do
      invalid_schema = 'Dynamic_test'
      definition = dynamic_model_definition(schema_name: invalid_schema)

      expect_name_format_error(definition, :schema_name, invalid_schema)
    end
  end

  describe 'field names' do
    it 'rejects invalid fields in dynamic model field_list' do
      definition = dynamic_model_definition(field_list: 'valid_field invalid]field')

      expect_name_format_error(definition, :field_list, 'invalid]field')
    end

    it 'rejects invalid fields that will be copied from a dynamic model table' do
      definition = dynamic_model_definition
      allow(definition).to receive(:default_field_list_array).and_return(['invalid]field'])

      expect_name_format_error(definition, :field_list, 'invalid]field')
    end

    it 'rejects invalid fields in activity log field lists' do
      definition = activity_log_definition(field_list: 'invalid]field')
      expect_name_format_error(definition, :field_list, 'invalid]field')

      definition = activity_log_definition(blank_log_field_list: 'invalid]field')
      expect_name_format_error(definition, :blank_log_field_list, 'invalid]field')
    end

    it 'rejects invalid external identifier fields' do
      definition = external_identifier_definition(extra_fields: 'valid_field invalid]field')
      expect_name_format_error(definition, :extra_fields, 'invalid]field')

      definition = external_identifier_definition(external_id_attribute: 'invalid]field_id')
      expect_name_format_error(definition, :external_id_attribute, 'invalid]field_id')
    end

    it 'rejects an external identifier attribute containing a separator as a single name' do
      definition = external_identifier_definition(external_id_attribute: 'study cohort_id')

      expect_name_format_error(definition, :external_id_attribute, 'study cohort_id')
    end

    it 'reports an invalid external identifier attribute without raising when the table exists' do
      definition = external_identifier_definition(external_id_attribute: 'study cohort_id')
      allow(Admin::MigrationGenerator).to receive(:table_or_view_exists?).and_return(true)
      allow(Admin::MigrationGenerator).to receive(:table_column_names).and_return(['valid_external_id'])

      expect { definition.valid? }.not_to raise_error
      expect(definition.errors[:external_id_attribute]).to include(
        'must only include lowercase letters, numbers and underscores, starting with a letter: study cohort_id'
      )
    end

    it 'rejects empty and non-string entries from activity log extra log types' do
      definition = activity_log_definition(disabled: false)
      allow(OptionConfigs::ActivityLogOptions).to receive(:fields_for_all_in).and_return(['', true])

      expect(definition).not_to be_valid
      expect(definition.errors[:extra_log_types]).to include(
        'must only include lowercase letters, numbers and underscores, starting with a letter: '
      )
      expect(definition.errors[:extra_log_types]).to include(
        'must only include lowercase letters, numbers and underscores, starting with a letter: true'
      )
    end

    it 'rejects a discovered table column name containing a space' do
      definition = dynamic_model_definition
      allow(definition).to receive(:default_field_list_array).and_return(['visit date'])

      expect_name_format_error(definition, :field_list, 'visit date')
    end

    it 'rejects invalid fields from activity log extra log types' do
      definition = activity_log_definition(disabled: false)
      allow(OptionConfigs::ActivityLogOptions).to receive(:fields_for_all_in).and_return(['VisitDate'])

      expect_name_format_error(definition, :extra_log_types, 'VisitDate')
    end
  end

  describe 'valid names' do
    it 'saves definitions with valid names and digit-containing field names' do
      dynamic_model = prepare_disabled_definition(
        dynamic_model_definition(field_list: 'day_1_morning_bp_1_sys')
      )
      expect(dynamic_model.save).to be(true), dynamic_model.errors.full_messages.join(', ')

      activity_log = prepare_disabled_definition(
        activity_log_definition(
          name: 'Validation Log',
          field_list: 'day_1_morning_bp_1_sys',
          blank_log_field_list: 'day_1_morning_bp_1_sys'
        )
      )
      expect(activity_log.save).to be(true), activity_log.errors.full_messages.join(', ')

      external_identifier = prepare_disabled_definition(
        external_identifier_definition(extra_fields: 'day_1_morning_bp_1_sys')
      )
      expect(external_identifier.save).to be(true), external_identifier.errors.full_messages.join(', ')
    end

    it 'accepts space-separated field names using the configured list parser' do
      definition = dynamic_model_definition(field_list: 'first_field second_field')

      expect(definition).to be_valid, definition.errors.full_messages.join(', ')
    end

    it 'ignores leading and trailing separators in field lists' do
      definition = dynamic_model_definition(field_list: ' first_field, second_field, ')

      expect(definition).to be_valid, definition.errors.full_messages.join(', ')
      expect(definition.field_list_array).to eq(%w[first_field second_field])
    end
  end

  it 'rejects invalid names when an already-persisted definition is saved again' do
    dynamic_model = prepare_disabled_definition(dynamic_model_definition)
    expect(dynamic_model.save).to be(true), dynamic_model.errors.full_messages.join(', ')
    dynamic_model.table_name = 'Invalid_table'
    expect(dynamic_model.save).to be(false)
    expect(dynamic_model.errors[:table_name]).to include(
      'must only include lowercase letters, numbers and underscores, starting with a letter: Invalid_table'
    )

    activity_log = prepare_disabled_definition(activity_log_definition(name: 'Validation Log'))
    expect(activity_log.save).to be(true), activity_log.errors.full_messages.join(', ')
    allow(activity_log).to receive(:generate_table_name).and_return('Invalid_table')
    expect(activity_log.save).to be(false)
    expect(activity_log.errors[:table_name]).to include(
      'must only include lowercase letters, numbers and underscores, starting with a letter: Invalid_table'
    )

    external_identifier = prepare_disabled_definition(external_identifier_definition)
    expect(external_identifier.save).to be(true), external_identifier.errors.full_messages.join(', ')
    external_identifier.extra_fields = 'invalid]field'
    expect(external_identifier.save).to be(false)
    expect(external_identifier.errors[:extra_fields]).to include(
      'must only include lowercase letters, numbers and underscores, starting with a letter: invalid]field'
    )
  end

  # Purpose: extra log type fields are checked against the current options on enabled activity logs,
  # including after the options change on the same object, and are not checked for disabled definitions.
  describe 'extra log type field names' do
    let(:valid_extra_log_types) { "step_1:\n  label: Step 1\n  fields:\n    - valid_field\n" }
    let(:invalid_extra_log_types) { "step_1:\n  label: Step 1\n  fields:\n    - VisitDate\n" }
    let(:invalid_message) do
      'must only include lowercase letters, numbers and underscores, starting with a letter: VisitDate'
    end

    # Enabled definitions parse their real options. Migrations are stubbed so no tables are changed.
    def activity_log_with_extra_types(extra_log_types, disabled:)
      definition = activity_log_definition(disabled:)
      definition.extra_log_types = extra_log_types
      %i[generate_migration generate_create_migration run_migration add_model_to_list handle_config_triggers
         reset_active_model_configurations! other_regenerate_actions handle_disabled
         reload_routes_after_definition_change handle_placeholder_fields].each do |method|
        allow(definition).to receive(method) if definition.respond_to?(method, true)
      end
      definition
    end

    it 'checks extra log type fields on the same object after its options change' do
      definition = activity_log_with_extra_types(valid_extra_log_types, disabled: false)
      expect(definition).to be_valid, definition.errors.full_messages.join(', ')

      definition.extra_log_types = invalid_extra_log_types
      expect(definition).not_to be_valid
      expect(definition.errors[:extra_log_types]).to include(invalid_message)
    end

    it 'checks extra log type fields after a definition with changed options is re-enabled' do
      definition = activity_log_with_extra_types(valid_extra_log_types, disabled: false)
      expect(definition).to be_valid, definition.errors.full_messages.join(', ')

      # Simulates a save while disabled: the changed options are stored, and the changes are applied
      definition.disabled = true
      definition.extra_log_types = invalid_extra_log_types
      definition.changes_applied

      definition.disabled = false
      expect(definition).not_to be_valid
      expect(definition.errors[:extra_log_types]).to include(invalid_message)
    end

    it 'does not check extra log type fields for disabled definitions' do
      definition = activity_log_with_extra_types(invalid_extra_log_types, disabled: true)
      definition.valid?

      expect(definition.errors[:extra_log_types]).to be_empty
    end
  end
end
