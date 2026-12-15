# frozen_string_literal: true

#
# Helper methods for generating API documentation in admin definition panels.
# Used by the admin/common/_api_panel.html.erb partial to display REST API endpoints,
# curl examples, field definitions, and save trigger usage for dynamic definitions and reports.
module AdminApiDefinitionsHelper
  # Standard fields that should be excluded from API field listings
  STANDARD_FIELDS = %w[id created_at updated_at contactid user_id master_id].freeze

  #
  # Generate the namespaced API path for a definition instance.
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [String] a path such as:
  #   /app_types/{{app_type_id}}/masters/{{master_id}}/dynamic_model/contact_infos
  def api_base_path(object_instance)
    segments = object_instance.base_route_segments
    app_type_path = '/app_types/{{app_type_id}}'
    if api_master_nested?(object_instance)
      "#{app_type_path}/masters/{{master_id}}/#{segments}"
    else
      "#{app_type_path}/#{segments}"
    end
  end

  #
  # Check if the resource is nested under /masters/
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [Boolean]
  def api_master_nested?(object_instance)
    if object_instance.respond_to?(:foreign_key_name)
      object_instance.foreign_key_name.present?
    else
      # Activity logs and external identifiers are always master-nested
      true
    end
  end

  #
  # Generate API endpoint definitions for a resource.
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [Array<Hash>] list of endpoint definitions with :method, :path, :description keys
  def api_endpoints(object_instance)
    base = api_base_path(object_instance)
    endpoints = [
      { method: 'GET', path: "#{base}.json", description: 'Index (list all)' },
      { method: 'GET', path: "#{base}/{id}.json", description: 'Read (show one)' },
      { method: 'POST', path: "#{base}.json", description: 'Create' },
      { method: 'PUT', path: "#{base}/{id}.json", description: 'Update' }
    ]

    # Activity logs have extra_log_type sub-routes
    if object_instance.is_a?(ActivityLog)
      object_instance.option_configs_names&.each do |elt_name|
        next if elt_name.in?(%i[primary blank_log])

        endpoints << { method: 'POST', path: "#{base}/#{elt_name}.json",
                       description: "Create (#{elt_name})" }
        endpoints << { method: 'GET', path: "#{base}/#{elt_name}/{id}.json",
                       description: "Read (#{elt_name})" }
      end
    end

    endpoints
  end

  #
  # Generate the user-facing fields list, excluding standard fields.
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [Array<Hash>] list of field definitions with :name and :type keys
  def api_fields(object_instance)
    return [] unless object_instance.respond_to?(:table_columns) && object_instance.table_or_view_ready?

    object_instance.table_columns.filter_map do |col|
      next if col.name.in?(STANDARD_FIELDS)

      { name: col.name, type: col.type.to_s }
    end
  end

  #
  # Generate an unordered list of fields and types for display.
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [String]
  def api_fields_list(object_instance)
    res = '<ul class="api-panel__fields-list">'
    api_fields(object_instance).each do |f|
      res += "<li><code>#{f[:name]}</code>: #{f[:type]}</li>"
    end
    res += '</ul>'
    res.html_safe
  end

  #
  # Generate a YAML-like string of fields and types for display.
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [String]
  def api_fields_yaml(object_instance)
    api_fields(object_instance).map do |f|
      "#{f[:name]}:\n  type: #{f[:type]}"
    end.join("\n")
  end

  #
  # The wrapper key that must be used when posting JSON to the create/update
  # endpoints for a dynamic definition. The controllers call
  # +params.require(<key>)+ to extract attributes from the body, so the body
  # fields must be nested under this key.
  #
  # For dynamic models and activity logs the key is the implementation class
  # name with the namespace separator collapsed to a single underscore, e.g.
  # +dynamic_model_contact_info+ or +activity_log_press_assignment+.
  # For external identifiers it is the singularized table name, e.g. +scantron_id+.
  #
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [String] the wrapping key for the JSON body
  def api_params_key(object_instance)
    object_instance.full_item_type_name.gsub('__', '_')
  end

  #
  # Generate a sample JSON body with field names and placeholder values
  # for use in curl examples. The fields are wrapped under the controller's
  # required params key (see #api_params_key) so the body matches what the
  # API endpoint actually expects.
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [String] JSON-formatted body string
  def api_sample_json_body(object_instance)
    key = api_params_key(object_instance)
    fields = api_fields(object_instance)
    # Activity logs support an embedded_item payload that creates/updates the
    # related primary record in the same API call. Surface it in examples so
    # admins can see where to insert that nested data.
    include_embedded = object_instance.is_a?(ActivityLog)
    return "{\n  \"#{key}\": {#{"\n    \"embedded_item\": {}\n  " if include_embedded}}\n}" if fields.empty?

    pairs = fields.map do |f|
      value = case f[:type]
              when 'integer', 'bigint' then '0'
              when 'float', 'decimal' then '0.0'
              when 'boolean' then 'false'
              when 'date' then '"YYYY-MM-DD"'
              when 'datetime' then '"YYYY-MM-DDTHH:MM:SS"'
              else '""'
              end
      "    \"#{f[:name]}\": #{value}"
    end
    pairs << '    "embedded_item": {}' if include_embedded

    "{\n  \"#{key}\": {\n#{pairs.join(",\n")}\n  }\n}"
  end

  #
  # Generate a curl example for a given HTTP method and path.
  # @param method [String] HTTP method (GET, POST, PUT)
  # @param path [String] the API path
  # @param body [String, nil] optional JSON body
  # @return [String] the curl command
  def api_curl_example(method:, path:, body: nil)
    path = "/app_types/{{app_type_id}}#{path}" unless path.start_with?('/app_types/')
    curl = <<~CURL.chomp
      curl -X#{method} -H "Content-Type: application/json" \
      -H "X-User-Email: {{user_email}}" \\
      -H "X-User-Token: {{api_token}}" \\
      "{{base_url}}"\\
      "#{path}"
    CURL
    curl += " \\\n  -d '\n#{body}\n'" if body.present?
    curl
  end

  #
  # Generate a curl example for a report GET endpoint.
  # @param report [Report] the report record
  # @param format [String] the format extension ('json', 'csv', 'txt')
  # @param sa [String] the search attributes query string (already encoded)
  # @return [String] the curl command
  def api_report_curl_example(report, format:, sa:)
    <<~CURL.chomp
      curl -XGET -H "Content-Type: application/json" \\
      -H "X-User-Email: {{user_email}}" \\
      -H "X-User-Token: {{api_token}}" \\
      "{{base_url}}/app_types/{{app_type_id}}/reports/#{report.alt_resource_name}.#{format}?#{sa}"
    CURL
  end

  #
  # Generate save trigger YAML usage example for a report's pull_external_data GET.
  # @param report [Report] the report record
  # @param sa [String] the search attributes query string (already encoded)
  # @return [String] YAML-formatted save trigger example
  def api_report_save_trigger_example(report, sa:)
    <<~YAML
      _constants:
        api_user_email: {{user_email}}
        api_app_type: {{app_type_id}}
        api_shared_secret: {{api_token}}

      default:
        save_trigger:
          on_create:

            - pull_external_data:
              - get_report:
                  local_data: get_result
                  from:
                    url: "{{base_url}}/app_types/{{constants.api_app_type}}/reports/#{report.alt_resource_name}.json?#{sa}"
                    headers:
                      'X-User-Email': '{{constants.api_user_email}}'
                      'X-User-Token': '{{constants.api_shared_secret}}'
                    format: json
                    allow_empty_result: false
    YAML
  end

  #
  # Generate save trigger YAML usage example for pull_external_data.
  # The post_data block wraps the fields under the controller's required params
  # key (see #api_params_key) so that the request body matches what the API
  # endpoint actually expects.
  # @param object_instance [DynamicModel, ActivityLog, ExternalIdentifier] the definition
  # @return [String] YAML-formatted save trigger example
  def api_save_trigger_example(object_instance)
    base = api_base_path(object_instance).gsub('{{app_type_id}}', '{{constants.api_app_type}}')
    key = api_params_key(object_instance)
    fields = api_fields(object_instance)
    # Indentation note: after <<~YAML dedent strips 6 leading spaces from each
    # line below, "post_data:" sits at 12 spaces, the wrapper "#{key}:" at 14,
    # and field lines must be at 16 to nest under the wrapper key. Because the
    # interpolation point "      #{field_lines}" is also dedented by 6 spaces,
    # each field line itself must contain 16 leading spaces.
    field_lines = fields.map do |f|
      value = case f[:type]
              when 'integer', 'bigint' then '0'
              when 'float', 'decimal' then '0.0'
              when 'boolean' then 'false'
              else '""'
              end
      "                #{f[:name]}: #{value}"
    end
    # Activity logs support an embedded_item payload that creates/updates the
    # related primary record in the same API call. Surface it in examples so
    # admins can see where to insert that nested data.
    field_lines << '                embedded_item: {}' if object_instance.is_a?(ActivityLog)
    field_lines = field_lines.join("\n")

    <<~YAML
      _constants:
        api_user_email: {{user_email}}
        api_app_type: {{app_type_id}}
        api_shared_secret: {{api_token}}
        master_id: {master_id}
        item_id: {item_id}

      default:
        save_trigger:
          on_create:

            - pull_external_data:
              - get_record:
                  local_data: get_result
                  from:
                    url: "{{base_url}}#{base}/{{constants.item_id}}.json"
                    headers:
                      'X-User-Email': '{{constants.api_user_email}}'
                      'X-User-Token': '{{constants.api_shared_secret}}'
                    format: json
                    allow_empty_result: false

            - pull_external_data:
              - create_record:
                  force_not_editable_save: true
                  local_data: create_result
                  method: post
                  to:
                    url: "{{base_url}}#{base}.json"
                    format: json
                    allow_empty_result: false
                    headers:
                      'Content-Type': 'application/json'
                      'X-User-Email': '{{constants.api_user_email}}'
                      'X-User-Token': '{{constants.api_shared_secret}}'

                  post_data:
                    #{key}:
      #{field_lines}
    YAML
  end
end
