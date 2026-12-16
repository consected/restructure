# frozen_string_literal: true

class String
  #
  # Dump to YAML, having first simplified the data through a JSON
  # dump and parse cycle. Use an unlimited line width to avoid
  # line breaks in the YAML output.
  # The document marker is removed, including for single-line values such as '' or {},
  # which YAML would otherwise write as "--- ''" or "--- {}".
  # @param [Object] object
  # @return [String] YAML formatted string
  def self.yaml_dump(object)
    return unless object

    object = object.deep_stringify_keys if object.respond_to?(:deep_stringify_keys)
    h = JSON.parse(object.to_json)
    YAML.dump(h, line_width: -1)&.gsub(/^---\n/, '')&.sub(/\A--- /, '')
  end
end
