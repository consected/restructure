# frozen_string_literal: true

# Tests that encoded dynamic model options preserve backslashes when saved.
require 'rails_helper'

RSpec.describe Admin::DynamicModelsController, type: :controller do
  include ModelSupport
  include UserSupport

  before do
    create_admin
    sign_in @admin, scope: :admin
  end

  let!(:dynamic_model) do
    DynamicModel.create!(
      current_admin: @admin,
      name: 'Test Options Encoding Model',
      table_name: 'test_version_tracking_recs',
      schema_name: 'dynamic_test',
      category: 'test',
      field_list: 'test_field'
    )
  end

  def patch_encoded_options(dynamic_model, options_text)
    encoded = "<Base64Encoded>#{Base64.strict_encode64(options_text)}"
    patch :update, params: { id: dynamic_model.id, dynamic_model: { options: encoded } }
  end

  describe 'PATCH #update' do
    it 'preserves double-backslash sequences in encoded options' do
      options_text = <<~YAML
        default:
          label: 'A test \\\\(from Phil\\\\)'
          fields:
            - test_field
      YAML

      patch_encoded_options(dynamic_model, options_text)

      saved_label = YAML.safe_load(dynamic_model.reload.options).dig('default', 'label')
      expected_label = YAML.safe_load(options_text).dig('default', 'label')

      expect(saved_label).to eq(expected_label)
    end

    it 'preserves single-backslash sequences in encoded options' do
      options_text = <<~YAML
        default:
          label: 'A test \\(from Phil\\)'
          fields:
            - test_field
      YAML

      patch_encoded_options(dynamic_model, options_text)

      saved_label = YAML.safe_load(dynamic_model.reload.options).dig('default', 'label')
      expected_label = YAML.safe_load(options_text).dig('default', 'label')

      expect(saved_label).to eq(expected_label)
    end

    it 'remains stable when the saved options are re-submitted from the form' do
      options_text = <<~YAML
        default:
          label: 'A test \\\\(from Phil\\\\)'
          fields:
            - test_field
      YAML
      expected_label = YAML.safe_load(options_text).dig('default', 'label')

      patch_encoded_options(dynamic_model, options_text)
      first_saved_label = YAML.safe_load(dynamic_model.reload.options).dig('default', 'label')

      # Re-submit what the form would show, re-encoded from the saved options
      patch_encoded_options(dynamic_model, dynamic_model.options)

      expect(first_saved_label).to eq(expected_label)
      expect(YAML.safe_load(dynamic_model.reload.options).dig('default', 'label')).to eq(expected_label)
    end
  end
end
