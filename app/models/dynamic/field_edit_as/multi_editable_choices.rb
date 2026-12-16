# frozen_string_literal: true

module Dynamic
  module FieldEditAs
    #
    # Handle translation of data for multi_editable_choices field types
    class MultiEditableChoices
      #
      # Get the persistable value for the provided saved_value
      # The incoming parameter is a YAML string. This provides a mechanism for passing
      # an array or hash of data.
      # Accepted formats are:
      #   Hash {key: value}
      #   Array [key, value]
      #   Array [value]
      # @param [Array] saved_value - value from the param
      # @return [Array] <description>
      def self.persistable_value(saved_value)
        return unless saved_value.present?

        curr_val = YAML.safe_load(saved_value)
        return curr_val.to_a if curr_val.is_a? Hash
        return curr_val unless curr_val.is_a?(Array)

        # Map single element items to be a pair of the same. Array items are [key, value] pairs.
        curr_val.map do |v|
          next array_item_pair(v) if v.is_a?(Array)

          value = item_value(v)
          [value, value]
        end
      rescue Psych::Exception
        raise FphsException, 'multi_editable_choices: cannot parse the list value'
      end

      #
      # Numbers and booleans are converted to strings, since the list is stored in a string array column.
      # Other types (nil, nested arrays) are rejected rather than silently converted.
      # @param [Object] item - a list item, or an element of an array item
      # @return [String]
      def self.item_value(item)
        case item
        when String then item
        when Integer, Float, TrueClass, FalseClass then item.to_s
        else raise FphsException, 'multi_editable_choices: list items must be strings, numbers or booleans'
        end
      end
      private_class_method :item_value

      #
      # An array item is either a [key, value] pair, or a single [value] paired with itself
      # @param [Array] item
      # @return [Array] the [key, value] pair
      def self.array_item_pair(item)
        case item.length
        when 1
          value = item_value(item.first)
          [value, value]
        when 2
          item.map { |e| item_value(e) }
        else
          raise FphsException, 'multi_editable_choices: array items must be [key, value] or [value]'
        end
      end
      private_class_method :array_item_pair
    end
  end
end
