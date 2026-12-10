# frozen_string_literal: true

# Covers how Dynamic::FieldEditAs::Handler translates each submitted field on save, and that the
# translated values persist to a dynamic model record:
# - json/jsonb columns (col_type_json, see Dynamic::FieldEditAs::ColTypeJson) keep Hash and empty Hash
#   values, and a blank value clears the column
# - name-prefixed multi_editable_list_* fields are translated without edit_as.field_type configured,
#   as the edit form renders them by name
# Records are saved as MasterHandler does: the raw param is assigned, then translated values override it.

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

  def new_record
    DynamicModel::TestAllV2Field.new(master: @master, current_user: @user)
  end

  def save_values(record, values)
    params = ActionController::Parameters.new(values)
    record.assign_attributes(params.permit(*values.keys).to_h)
    described_class.new(record, params).translate_to_persistable.each { |k, v| record.send("#{k}=", v) }
    record.save!
    record
  end

  describe 'json column persistence (col_type_json)' do
    it 'saves a YAML mapping as a Hash' do
      expect(save_values(new_record, json: "name: Example\n").reload.json).to eq({ 'name' => 'Example' })
    end

    it 'keeps an empty Hash, rather than clearing it, when resubmitted unchanged' do
      displayed = Dynamic::FieldEditAs::ColTypeJson.display_value({})
      expect(save_values(new_record, json: displayed).reload.json).to eq({})
    end

    it 'stores nil for a blank submitted value, so the column is cleared' do
      expect(save_values(new_record, json: '').reload.json).to be_nil
    end
  end

  describe 'name-prefixed field types without edit_as.field_type' do
    it 'translates a multi_editable_list_ field to one entry per line' do
      expect(save_values(new_record, multi_editable_list_def: "one\ntwo\n").reload.multi_editable_list_def).to eq(
        %w[one two]
      )
    end

    it 'does not translate a field with no matching field type' do
      params = ActionController::Parameters.new(a_string: 'value')

      expect(described_class.new(new_record, params).translate_to_persistable).not_to have_key(:a_string)
    end
  end
end
