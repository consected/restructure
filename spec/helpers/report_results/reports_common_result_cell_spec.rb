# frozen_string_literal: true

# ReportsCommonResultCell Spec
#
# Tests the cell content rendering for report table cells, specifically focusing on
# the embedded_block feature that displays dynamic model and activity log records
# in a modal dialog when clicked.
#
# Test Coverage:
# - #cell_content_for_embedded_block: Generates HTML for opening records in a modal
#   - Handles plain URLs like /dynamic_model/table_name/123
#   - Handles markdown format links like [Label](/dynamic_model/table_name/123)
#   - Handles activity log URLs like /activity_log/log_type/456
#   - Handles edit mode URLs ending with /edit (GitHub #325)
# - #cell_content_for_url: Renders cell content as a link in a new tab (GitHub #1053)
#   - Handles markdown format [text](url) correctly
#   - Falls back to plain text when content doesn't match markdown link format
#   - Handles nil and blank content gracefully
# - #cell_content_for_yaml: Renders JSON-compatible Hash and Array values as escaped,
#   read-only YAML CodeMirror editors.

require 'rails_helper'

RSpec.describe ReportResults::ReportsCommonResultCell do
  let(:table_name) { 'dynamic_model__test_items' }
  let(:col_name) { 'edit_link' }
  let(:col_tag) { nil }
  let(:col_show_as) { 'embedded_block' }
  let(:selection_options) { double('selection_options') }

  def build_cell(content)
    described_class.new(table_name, content, col_name, col_tag, col_show_as, selection_options)
  end

  describe '#cell_content_for_yaml' do
    let(:col_show_as) { 'yaml' }

    it 'renders a Hash as escaped YAML with string keys in a read-only editor' do
      html = build_cell({ unsafe: '<script>alert(1)</script>', nested: { enabled: true } })
             .cell_content_for_yaml

      expect(html).to include('class="report-yaml"')
      expect(html).to include('class="report-yaml__editor"')
      expect(html).to include('data-read-only="true"')
      expect(html).to include('unsafe:')
      expect(html).to include('enabled: true')
      expect(html).not_to include(':unsafe:')
      expect(html).to include('&lt;script&gt;alert(1)&lt;/script&gt;')
      expect(html).not_to include('<script>')
    end

    it 'renders a JSON-encoded Array as YAML' do
      html = build_cell('[{"name":"first"},{"name":"second"}]').cell_content_for_yaml

      expect(YAML.safe_load(CGI.unescapeHTML(html[%r{<textarea[^>]*>(.*?)</textarea>}m, 1])))
        .to eq([{ 'name' => 'first' }, { 'name' => 'second' }])
    end

    it 'shows the editor in a collapsed section, opened by a caret that targets it' do
      html = build_cell({ 'name' => 'value' }).cell_content_for_yaml
      target = html[/data-target="#([^"]+)"/, 1]

      expect(target).to be_present
      expect(html).to include(%(<div id="#{target}" class="collapse report-yaml__collapse">))
      expect(html).to include('class="glyphicon glyphicon-triangle-right report-yaml__caret"')
    end
  end

  describe '#html_tag for YAML' do
    it 'maps YAML to the nil wrapper tag for table, list, and common cells' do
      classes = [
        described_class,
        ReportResults::ReportsTableResultCell,
        ReportResults::ReportsListResultCell
      ]

      classes.each do |cell_class|
        cell = cell_class.new(table_name, { 'name' => 'value' }, col_name, col_tag, 'yaml', selection_options)
        expect(cell.html_tag).to be_nil
      end
    end
  end

  describe '#cell_content_for_multi_editable_choices and #cell_content_for_multi_editable_list' do
    let(:col_show_as) { 'multi_editable_choices' }

    it 'shows each key and value pair as a list item in the form it is edited in' do
      html = build_cell([%w[apple Apple], %w[banana Banana]]).cell_content_for_multi_editable_choices

      expect(html.scan('<li class="report-list-items">apple: Apple</li>').length).to eq 1
      expect(html).to include('<li class="report-list-items">banana: Banana</li>')
    end

    it 'escapes markup in the keys and values' do
      html = build_cell([['<b>x</b>', 'y']]).cell_content_for_multi_editable_choices

      expect(html).to include('&lt;b&gt;x&lt;/b&gt;: y')
      expect(html).not_to include('<b>')
    end

    it 'shows a value that is not a list as escaped text' do
      expect(build_cell({ 'a' => '<b>x</b>' }).cell_content_for_multi_editable_choices).not_to include('<b>')
      expect(build_cell('one <i>two</i>').cell_content_for_multi_editable_list).to include('one &lt;i&gt;two')
    end

    it 'shows JSON text holding a list as list items' do
      html = build_cell('[["apple","Apple"]]').cell_content_for_multi_editable_choices

      expect(html).to include('<li class="report-list-items">apple: Apple</li>')
    end

    it 'shows each value of a multi editable list as a list item' do
      html = build_cell(%w[one two]).cell_content_for_multi_editable_list

      expect(html).to include('<li class="report-list-items">one</li>')
      expect(html).to include('<li class="report-list-items">two</li>')
    end

    it 'maps both multi editable show_as values to the ul wrapper tag for table, list, and common cells' do
      classes = [
        described_class,
        ReportResults::ReportsTableResultCell,
        ReportResults::ReportsListResultCell
      ]

      %w[multi_editable_choices multi_editable_list].each do |show_as|
        classes.each do |cell_class|
          cell = cell_class.new(table_name, %w[one], col_name, col_tag, show_as, selection_options)
          expect(cell.html_tag).to eq 'ul'
        end
      end
    end
  end

  describe '#cell_content_for_embedded_block' do
    describe 'edge cases' do
      it 'returns blank content unchanged' do
        expect(build_cell('').cell_content_for_embedded_block).to eq('')
      end

      it 'returns nil content as nil' do
        expect(build_cell(nil).cell_content_for_embedded_block).to be_nil
      end
    end

    describe 'URL parsing' do
      shared_examples 'parses URL correctly' do |url, expected|
        it "extracts correct attributes from #{url}" do
          html = build_cell(url).cell_content_for_embedded_block

          expect(html).to include("data-id=\"#{expected[:id]}\"")
          expect(html).not_to include('data-id="edit"')
          expect(html).to include("data-model-name=\"#{expected[:model_name]}\"")

          expect(html).to include("data-master-id=\"#{expected[:master_id]}\"") if expected[:master_id]

          if expected[:edit_mode]
            expect(html).to include('data-edit-mode="true"')
          else
            expect(html).not_to include('data-edit-mode')
          end
        end
      end

      context 'with dynamic model URLs' do
        include_examples 'parses URL correctly',
                         '/dynamic_model/datadic_variables/123',
                         { id: '123', model_name: 'dynamic_model__datadic_variable', edit_mode: false }

        include_examples 'parses URL correctly',
                         '/masters/789/dynamic_model/test_items/456',
                         { id: '456', model_name: 'dynamic_model__test_item', master_id: '789', edit_mode: false }

        include_examples 'parses URL correctly',
                         '/dynamic_model/datadic_variables/123/edit',
                         { id: '123', model_name: 'dynamic_model__datadic_variable', edit_mode: true }

        include_examples 'parses URL correctly',
                         '/masters/999/dynamic_model/test_items/123/edit',
                         { id: '123', model_name: 'dynamic_model__test_item', master_id: '999', edit_mode: true }
      end

      context 'with activity log URLs' do
        include_examples 'parses URL correctly',
                         '/activity_log/test_processes/456',
                         { id: '456', model_name: 'activity_log__test_process', edit_mode: false }

        include_examples 'parses URL correctly',
                         '/activity_log/test_processes/456/edit',
                         { id: '456', model_name: 'activity_log__test_process', edit_mode: true }
      end
    end

    describe 'HTML generation' do
      it 'generates link with correct attributes for plain URL' do
        html = build_cell('/dynamic_model/datadic_variables/123').cell_content_for_embedded_block

        expect(html).to include('href="/dynamic_model/datadic_variables/123"')
        expect(html).to include('data-remote="true"')
        expect(html).to include('class="report-embedded-block-link glyphicon glyphicon-tasks"')
        expect(html).to include('data-preprocessor="report_embed_dynamic_block"')
      end

      it 'generates link with label for markdown format' do
        html = build_cell('[Edit Item](/dynamic_model/datadic_variables/456)').cell_content_for_embedded_block

        expect(html).to include('>Edit Item</a>')
        expect(html).to include('href="/dynamic_model/datadic_variables/456"')
      end

      it 'generates target div with correct id' do
        html = build_cell('/dynamic_model/test/789').cell_content_for_embedded_block

        expect(html).to include('id="report-result-embedded-block--789"')
        expect(html).to include('class="report-temp-embedded-block"')
      end

      it 'preserves full URL including /edit for edit mode' do
        html = build_cell('/dynamic_model/test/123/edit').cell_content_for_embedded_block

        expect(html).to include('href="/dynamic_model/test/123/edit"')
      end
    end
  end

  describe '#cell_content_for_url' do
    # Override col_show_as to 'url' for these tests
    let(:col_show_as) { 'url' }

    it 'renders markdown format [text](url) as a link' do
      html = build_cell('[Click here](https://example.com/page)').cell_content_for_url

      expect(html).to include('href="https://example.com/page"')
      expect(html).to include('>Click here</a>')
      expect(html).to include('target="_blank"')
    end

    it 'falls back to showing plain text when content is not markdown link format' do
      result = build_cell('just some plain text').cell_content_for_url

      expect(result).to eq('just some plain text')
    end

    it 'returns nil when content is nil' do
      result = build_cell(nil).cell_content_for_url

      expect(result).to be_nil
    end

    it 'returns blank content as-is when content is empty' do
      result = build_cell('').cell_content_for_url

      expect(result).to eq('')
    end

    it 'falls back to showing a plain URL as text when not in markdown format' do
      result = build_cell('https://example.com').cell_content_for_url

      expect(result).to eq('https://example.com')
    end

    it 'html-escapes the URL in the href attribute' do
      result = build_cell('[text](https://example.com/path?a=1&b=2)').cell_content_for_url

      expect(result).to include('href="https://example.com/path?a=1&amp;b=2"')
    end

    it 'falls back to plain text for javascript: protocol URLs' do
      result = build_cell('[click](javascript:alert(1))').cell_content_for_url

      expect(result).not_to include('<a ')
      expect(result).to include('javascript:alert(1)')
    end
  end
end
