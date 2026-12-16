# frozen_string_literal: true

module Reports
  #
  # Column show_as values that report view_options apply automatically, shared by the report results tables and
  # by the response to an edit, so an edited row is shown as the results table shows it.
  module AutomaticShowAs
    JSON_COLUMN_TYPES = %w[json jsonb].freeze

    # Multi editable field types, matched in the same way as Dynamic::FieldEditAs::Handler
    MULTI_EDITABLE_TYPES = %w[multi_editable_list multi_editable_choices].freeze

    #
    # @param view_options [OptionConfigs::ViewOptions] the report's view_options
    # @param column_type [String, nil] the column's database type name, such as json or jsonb
    # @param value [Object] the cell value
    # @param column_name [String, nil] the column name, used when the field has no edit_as field_type
    # @param field_type [String, nil] the edit_as field_type configured for the field, if any
    # @return [String, nil] 'checkbox', 'yaml', 'multi_editable_list', 'multi_editable_choices' or nil when no
    #   automatic show_as applies
    def self.for_value(view_options, column_type, value, column_name: nil, field_type: nil)
      return 'checkbox' if view_options&.show_all_booleans_as_checkboxed && [true, false].include?(value)
      return 'yaml' if view_options&.show_all_json_as_yaml && JSON_COLUMN_TYPES.include?(column_type.to_s)

      multi_editable_show_as(column_name, field_type)
    end

    # As the edit form does, an edit_as field_type takes precedence over the name prefix
    def self.multi_editable_show_as(column_name, field_type)
      if field_type.present?
        MULTI_EDITABLE_TYPES.find { |type| field_type.to_s.include?(type) }
      else
        MULTI_EDITABLE_TYPES.find { |type| column_name.to_s.start_with?("#{type}_") }
      end
    end
  end
end
