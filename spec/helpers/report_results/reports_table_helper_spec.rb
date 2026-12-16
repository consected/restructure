# frozen_string_literal: true

# ReportResults::ReportsTableHelper Spec - Issue #1000
#
# Tests that report_table_header_cache_key produces different cache keys
# when the editable? state differs (e.g., embedded vs non-embedded context).
#
# The bug: the cache key does not include whether the report is editable
# in the current context. When a user views a report with edit_model configured
# (non-embedded), the header is cached WITH an extra <th> for the edit button.
# When the admin preview renders the same report (@embedded_report=true),
# editable? returns nil, but the same cache key is used, so the stale header
# with the extra <th> is served. Data rows don't have the extra <td>, causing
# all column headers to be shifted by one position.
#
# Test Coverage:
# - report_table_header_cache_key returns different keys for editable vs non-editable contexts
# - This test FAILS against the current code because editable? is not part of the cache key
# - JSON report cells use YAML show-as automatically when configured, without
#   overriding explicit column options or changing unrelated values

require 'rails_helper'

RSpec.describe ReportResults::ReportsTableHelper, type: :helper do
  include ModelSupport

  before(:all) do
    create_admin
    create_user

    @report = Report.create!(
      current_admin: @admin,
      name: "Cache Key Test #{SecureRandom.hex(4)}",
      description: 'Test report for cache key editable state',
      sql: 'select * from player_infos limit 1',
      search_attrs: '',
      disabled: false,
      report_type: 'regular_report',
      auto: false,
      searchable: false,
      position: nil,
      edit_model: 'player_infos',
      edit_field_names: 'first_name,last_name'
    )
  end

  after(:all) do
    @report&.update(disabled: true, current_admin: @admin) if @report&.persisted?
  end

  describe '#report_table_header_cache_key' do
    let(:data_reference) do
      double('DataReference', schema_name: 'ml_app', table_name: 'player_infos')
    end

    let(:runner) do
      double('Runner', data_reference: data_reference)
    end

    before do
      # Set up the instance variables the helper expects
      helper.instance_variable_set(:@report, @report)
      helper.instance_variable_set(:@runner, runner)

      # Stub current_user/current_admin so partial_cache_key works
      helper.define_singleton_method(:current_user) { @user }
      helper.define_singleton_method(:current_admin) { nil }
      helper.instance_variable_set(:@user, @user)
    end

    it 'produces different cache keys when editable? returns different values' do
      # Non-embedded context: editable? returns true (edit_model is set, admin/user has access)
      helper.instance_variable_set(:@embedded_report, nil)
      helper.define_singleton_method(:current_admin) { @admin }
      helper.instance_variable_set(:@admin, @admin)
      non_embedded_key = helper.report_table_header_cache_key

      # Reset memoized state that partial_cache_key may have cached
      helper.instance_variable_set(:@item_updates, nil)

      # Embedded context: editable? returns nil (short-circuits because @embedded_report is set)
      helper.instance_variable_set(:@embedded_report, true)
      embedded_key = helper.report_table_header_cache_key

      # These should be DIFFERENT because the header content differs based on editable? state.
      # This assertion FAILS with the current code because the cache key does not include
      # the editable? state — both contexts produce the same key, causing stale headers.
      expect(non_embedded_key).not_to eq(embedded_key),
        'Cache keys should differ between embedded (non-editable) and non-embedded (editable) contexts, ' \
        "but both produced: #{non_embedded_key}"
    end
  end

  describe 'automatic result-cell show-as options' do
    before do
      connection = ActiveRecord::Base.connection
      connection.execute('DROP TABLE IF EXISTS pg_temp.report_type_probe')
      connection.execute('CREATE TEMP TABLE report_type_probe (doc_json json, doc_jsonb jsonb, tags text[], name varchar)')
      connection.execute(<<~SQL.squish)
        INSERT INTO report_type_probe VALUES
          ('{"name":"value"}', '{"name":"value"}', '{one,two}', 'value'),
          ('{"name":"other"}', '{"name":"other"}', '{three}', 'other')
      SQL
      helper.instance_variable_set(:@result_tables, ['test_items'])
      helper.instance_variable_set(:@col_tags, {})
      helper.instance_variable_set(:@show_as, {})
      helper.instance_variable_set(:@col_classes, {})
      helper.instance_variable_set(:@alt_column_header, {})
      allow(helper).to receive(:selection_options_handler_for)
        .and_return(double('selection_options', edit_as_field_type_for: nil))
    end

    after do
      ActiveRecord::Base.connection.execute('DROP TABLE IF EXISTS pg_temp.report_type_probe')
    end

    # Runs the query as the report runner does, including its per-column type map, so the column types are set up
    # in the same way as for a report. The first column is named metadata, the others field_N.
    def use_result_column(*column_sqls)
      connection = ActiveRecord::Base.connection
      aliases = column_sqls.each_index.map { |i| i.zero? ? 'metadata' : "field_#{i}" }
      select_list = column_sqls.zip(aliases).map { |column_sql, field| "#{column_sql} AS #{field}" }.join(', ')
      result = connection.execute("SELECT #{select_list} FROM report_type_probe ORDER BY name")
      result.type_map = PG::BasicTypeMapForResults.new(connection.raw_connection).build_column_map(result)
      helper.instance_variable_set(:@results, result)
      helper.instance_variable_set(:@column_types, helper.column_types)
    end

    def set_view_options(json:, checkbox: false)
      helper.instance_variable_set(
        :@view_options,
        double(
          'ViewOptions',
          show_all_json_as_yaml: json,
          show_all_booleans_as_checkboxed: checkbox,
          humanize_column_names: false,
          hide_list_labels_for_empty_content: false
        )
      )
    end

    %i[report_table_result_cell report_list_result_cell].each do |helper_method|
      it "#{helper_method} renders a jsonb column as YAML when enabled, for an aliased two-row result" do
        set_view_options(json: true)
        use_result_column('doc_jsonb')

        html = helper.public_send(helper_method, 0, { 'name' => 'value' })

        expect(html).to include('class="report-yaml__editor"')
        expect(helper.instance_variable_get(:@show_as)['metadata']).to eq('yaml')
      end

      it "#{helper_method} renders a json column as YAML when enabled" do
        set_view_options(json: true)
        use_result_column('doc_json')

        html = helper.public_send(helper_method, 0, '{"name":"value"}')

        expect(html).to include('class="report-yaml__editor"')
      end

      it "#{helper_method} leaves explicit column show_as configuration in place" do
        set_view_options(json: true)
        use_result_column('doc_jsonb')
        helper.instance_variable_set(:@show_as, 'metadata' => 'fixed-pre')

        html = helper.public_send(helper_method, 0, { 'name' => 'value' })

        expect(html).not_to include('report-yaml')
        expect(helper.instance_variable_get(:@show_as)['metadata']).to eq('fixed-pre')
      end

      it "#{helper_method} does not convert ordinary string cells that resemble JSON" do
        set_view_options(json: true)
        use_result_column('name')

        html = helper.public_send(helper_method, 0, '{"name":"value"}')

        expect(html).not_to include('report-yaml')
      end

      it "#{helper_method} does not convert non-JSON array columns to YAML" do
        set_view_options(json: true)
        use_result_column('tags')

        html = helper.public_send(helper_method, 0, %w[one two])

        expect(html).not_to include('report-yaml')
        expect(helper.instance_variable_get(:@show_as)['metadata']).to be_nil
      end

      it "#{helper_method} renders a jsonb expression as YAML, typed by its output type" do
        set_view_options(json: true)
        use_result_column(%q('{"a":1}'::jsonb))

        html = helper.public_send(helper_method, 0, { 'a' => 1 })

        expect(html).to include('class="report-yaml__editor"')
      end
    end

    it 'identifies a jsonb column at a later index of a small result, after a non-JSON field' do
      set_view_options(json: true)
      use_result_column('name', 'doc_jsonb')

      html = helper.report_table_result_cell(1, { 'name' => 'value' })

      expect(html).to include('class="report-yaml__editor"')
      expect(helper.instance_variable_get(:@show_as)['field_1']).to eq('yaml')
    end

    it 'leaves JSON values unchanged when the option is disabled' do
      set_view_options(json: false)
      use_result_column('doc_jsonb')

      html = helper.report_table_result_cell(0, { 'name' => 'value' })

      expect(html).not_to include('report-yaml')
    end
  end
end
