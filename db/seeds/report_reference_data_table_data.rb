# frozen_string_literal: true

module Seeds
  module ReportReferenceDataTableData
    def self.setup
      log "In #{self}.setup"

      # Preserve the report SQL exactly, including Handlebars placeholders and line breaks.
      # rubocop:disable-next Rails/SquishedSQLHeredocs, Style/RedundantHeredocDelimiterQuotes
      sql = <<~'SQL'
        with dms as (
          select table_name dm_table_name from ml_app.dynamic_models
          where table_name = '{{table_name}}'
        )
        select
         {{#is col_names "includes" "id"}}t.id,{{/is}}
         {{#if user_can.access}}{{master_route_prefix}} || '/{{resource_model.base_route_segments}}/' || {{id_field}} "[link]", {{/if}}
         t.*
        from (
          select
          {{table_fields}},
          ROW_NUMBER() over () _row_number
        from
          {{schema_name}}.{{table_name}}
        order by {{#is col_names "includes" "id"}}id{{else}}1{{/is}}
        ) t
        left join dms on dms.dm_table_name is not null
        where
          (:min_row is null or _row_number >= :min_row)
          {{#is col_names "includes" "id"}}and (:id is null or id = :id){{/is}}
          {{#is col_names "includes" "master_id"}}and (:master_id is null or master_id = :master_id){{/is}}
          {{#is col_names "includes" "redcap_survey_identifier"}}and (:redcap_survey_identifier is null or redcap_survey_identifier = :redcap_survey_identifier){{/is}}
          {{#is col_names "includes" "record_id"}}and (:record_id is null or record_id = :record_id){{/is}}
          {{#is col_names "includes" "extra_log_type"}}and (:extra_log_type is null or extra_log_type = :extra_log_type){{/is}}
          {{#is col_names "includes" "user_id"}}and (:user_id is null or user_id = :user_id){{/is}}
          {{#is col_names "includes" "disabled"}}and (:disabled is null or :disabled = 'active' and not coalesce(disabled, false) or :disabled = 'disabled' and coalesce(disabled, false)){{/is}}
        {{#is col_names "includes" "id"}}order by case when coalesce(:order, 'asc') = 'asc' then id else id * -1 end {{/is}}
        limit :limit
        ;
      SQL

      search_attrs = <<~END_YAML
        limit:
          number:
            all: true
            multiple: single
            default: 50

        min_row:
          number:
            label: Start at row
            multiple: single
            all: true
            default: '1'

        master_id:
          number:
            multiple: single
            all: true
            show_if: '{{#is col_names "includes" "master_id"}}true{{/is}}'

        redcap_survey_identifier:
          number:
            multiple: single
            all: true
            show_if: '{{#is col_names "includes" "redcap_survey_identifier"}}true{{/is}}'

        record_id:
          number:
            multiple: single
            all: true
            show_if: '{{#is col_names "includes" "record_id"}}true{{/is}}'

        user_id:
          user:
            multiple: single
            all: true
            show_if: '{{#is col_names "includes" "user_id"}}true{{/is}}'

        extra_log_type:
          text:
            multiple: single
            all: true
            show_if: '{{#is col_names "includes" "extra_log_type"}}true{{/is}}'

        id:
          number:
            multiple: single
            all: true
            show_if: '{{#is col_names "includes" "id"}}true{{/is}}'

        disabled:
          config_selector:
            multiple: single
            selections:
              active: active
              disabled: disabled
            all: true
            default: active
            show_if: |
              {{#is col_names "includes" "disabled"}}true{{/is}}

        order:
          config_selector:
            multiple: single
            selections:
              chronological: asc
              reverse: desc
            all: true
            default: asc
            show_if: |
              {{#is col_names "includes" "id"}}true{{/is}}
      END_YAML

      options = <<~END_YAML
        view_options:
          show_column_comments: true
          show_all_booleans_as_checkboxed: true
          show_all_json_as_yaml: true
          auto_submit_on_load: true

        list_options:
          hide_in_list: true

        column_options:
          show_as:
            '[link]': embedded_block
      END_YAML

      report = Report.find_or_initialize_by(short_name: 'table_data', item_type: 'reference-data')
      report.assign_attributes(
        name: 'Table Data',
        report_type: 'report',
        auto: nil,
        edit_model: '{{table_name}}',
        edit_field_names: '{{table_fields}}',
        sql:,
        search_attrs:,
        options:
      )
      report.disabled = false
      report.current_admin = Seeds.auto_admin
      report.save!

      log "Ran #{self}.setup"
    end
  end
end
