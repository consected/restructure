# frozen_string_literal: true

# Covers which fields Dynamic::FieldEditAs::Handler translates on save, and how each value is converted.
# Saving through the report controller (strong parameters, persistence and display) is covered end to end by
# spec/system/reports/report_user_config_new_record_spec.rb.

require 'rails_helper'

RSpec.describe Dynamic::FieldEditAs::Handler, type: :model do
  include ModelSupport
  include MasterSupport
  include TestFieldsDmSupport

  before(:all) do
    change_setting('AllowDynamicMigrations', true)
    create_admin
    create_user
    create_master
    setup_fields_dm
  end

  after(:all) do
    change_setting('AllowDynamicMigrations', false)
  end

  # The translated values for the submitted params
  def translate(values)
    record = DynamicModel::TestAllV2Field.new(master: @master, current_user: @user)
    described_class.new(record, ActionController::Parameters.new(values)).translate_to_persistable
  end

  it 'translates a json column YAML mapping to a Hash' do
    expect(translate(json: "name: Example\n")[:json]).to eq({ 'name' => 'Example' })
  end

  it 'keeps an empty json Hash, rather than translating it to nil' do
    expect(translate(json: "{}\n")[:json]).to eq({})
  end

  it 'translates a blank json value to nil, so the column is cleared' do
    expect(translate(json: '')[:json]).to be_nil
  end

  it 'translates a name-prefixed multi_editable_list_ field without edit_as.field_type' do
    expect(translate(multi_editable_list_def: "one\ntwo\n")[:multi_editable_list_def]).to eq(%w[one two])
  end

  it 'does not translate a name-prefixed field that was not submitted, so it is not cleared' do
    expect(translate(a_string: 'changed')).not_to have_key(:multi_editable_list_def)
  end

  it 'does not translate an array submitted for a name-prefixed field, so it is saved as submitted' do
    expect(translate(multi_editable_list_def: %w[one two])).not_to have_key(:multi_editable_list_def)
  end

  it 'does not translate a field with no matching field type' do
    expect(translate(a_string: 'value')).not_to have_key(:a_string)
  end
end
