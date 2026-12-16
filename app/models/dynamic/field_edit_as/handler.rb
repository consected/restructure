# frozen_string_literal: true

module Dynamic
  module FieldEditAs
    #
    # Handle the translation of received strong parameters
    # into persistable data according to specific {field_options: edit_as:} configurations
    # The translations are performed for the parameters with names containing
    # any one of the items in TransformFieldTypes.
    # This indicates which of the classes in FieldEditAs to use for translation
    class Handler
      attr_accessor :object_instance, :params

      # Field types requiring translation from a submitted param string into a
      # persistable value. Matching is done with `edit_as_field_type.include? f`
      # (substring match, not equality) below, so `col_type_json` also matches
      # the `col_type_jsonb` field type derived from jsonb columns - both are
      # handled by Dynamic::FieldEditAs::ColTypeJson, which parses the submitted
      # YAML text back into a Hash/Array for storage.
      TransformFieldTypes = %w[multi_editable_list multi_editable_choices col_type_json].freeze

      # Subset of TransformFieldTypes that are also matched by a name prefix, as the edit form templates are
      NameFieldTypes = %w[multi_editable_list multi_editable_choices].freeze

      #
      # Initialize with the object instance to be stored to, and the params from
      # the controller to translate
      # @param [UserBase] object_instance
      # @param [ActionController::Parameters] params
      def initialize(object_instance, params)
        self.object_instance = object_instance
        self.params = params
      end

      #
      # Translate all params in the @object_instance to a persistable value,
      # based on the edit_as configuration
      # Returns a hash of any params that have been updated, so they can be merged in
      # @param [Hash] errors - (optional) when provided, fields whose values cannot be translated are
      #                        added to it as field => user message, and are left out of the result.
      #                        Otherwise the translation error is raised.
      # @return [Hash]
      def translate_to_persistable(errors: nil)
        res = {}
        edit_as_field_types.each do |field_name, edit_as_field_type|
          use = TransformFieldTypes.find { |f| edit_as_field_type.include? f }
          next unless use

          # Only text submitted for the field is translated. A field that was not submitted must not be cleared,
          # and an array (already persistable, for example for an array column) is saved as it is.
          value = params[field_name]
          next unless value.is_a?(String)

          begin
            new_value = "dynamic/field_edit_as/#{use}".camelize.constantize.persistable_value(value)
          rescue InvalidFieldValue => e
            raise unless errors

            errors[field_name] = e.user_message
            next
          end

          res[field_name] = new_value
        end

        res
      end

      #
      # Name-prefixed fields are matched by name when rendering the edit form, so they are
      # translated the same way on save, without needing edit_as.field_type to be configured.
      # @param [String] field_name
      # @return [String, nil] the field name if it has a name-prefixed field type
      def self.name_field_type(field_name)
        field_name.to_s if NameFieldTypes.any? { |t| field_name.to_s.start_with?("#{t}_") }
      end

      #
      # Names of the fields whose submitted value is text converted by #translate_to_persistable.
      # These are submitted as strings, so they must be permitted as scalars, not only as arrays.
      # @param [Hash] field_options - field options, as from option_type_config.field_options
      # @param [Array<String>] column_names - column names of the model
      # @return [Array<String>]
      def self.text_field_names(field_options, column_names)
        column_names.map(&:to_s).select do |fn|
          field_type = field_options.dig(fn.to_sym, :edit_as, :field_type) || name_field_type(fn)
          field_type.present? && TransformFieldTypes.any? { |f| field_type.include? f }
        end
      end

      private

      #
      # Return a hash of field_options: <field>: edit_as: field_type: <field type value> as
      # { <field>: <field type value> }
      # The result uses column type for those that don't have a field_type specified
      # @return [Hash]
      def edit_as_field_types
        fo = object_instance.try(:option_type_config)&.field_options || {}
        cols = object_instance.class.columns_hash
        field_list = object_instance.attribute_names
        field_list.to_h do |fn|
          [
            fn.to_sym,
            fo.dig(fn.to_sym, :edit_as, :field_type) || self.class.name_field_type(fn) || "col_type_#{cols[fn].type}"
          ]
        end
      end
    end
  end
end
