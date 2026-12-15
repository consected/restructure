# frozen_string_literal: true

module Reports
  #
  # Column show_as values that report view_options apply automatically, shared by the report results tables and
  # by the response to an edit, so an edited row is shown as the results table shows it.
  module AutomaticShowAs
    JSON_COLUMN_TYPES = %w[json jsonb].freeze

    #
    # @param view_options [OptionConfigs::ViewOptions] the report's view_options
    # @param column_type [String, nil] the column's database type name, such as json or jsonb
    # @param value [Object] the cell value
    # @return [String, nil] 'checkbox', 'yaml' or nil when no automatic show_as applies
    def self.for_value(view_options, column_type, value)
      return 'checkbox' if view_options&.show_all_booleans_as_checkboxed && [true, false].include?(value)
      return 'yaml' if view_options&.show_all_json_as_yaml && JSON_COLUMN_TYPES.include?(column_type.to_s)

      nil
    end
  end
end
