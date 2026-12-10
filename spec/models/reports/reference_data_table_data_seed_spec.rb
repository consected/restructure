# frozen_string_literal: true

# Purpose: Verifies that the reference_data__table_data report is seeded idempotently
# with valid report options for browsing reference-data tables.

require 'rails_helper'

RSpec.describe 'Reference data table data report seed', type: :model do
  # This method is the behavior under test, despite its dynamic-finder-like name.
  # rubocop:disable-next Rails/DynamicFindBy
  subject(:report) { Report.find_by_alt_resource_name('reference_data__table_data') }

  before do
    Report.connection.execute(<<~SQL.squish)
      DELETE FROM report_history
      WHERE report_id IN (
        SELECT id FROM reports
        WHERE short_name = 'table_data' AND item_type = 'reference-data'
      )
    SQL
    Report.where(short_name: 'table_data', item_type: 'reference-data').delete_all
  end

  it 'creates the report with a resolvable reference-data resource name' do
    Seeds::ReportReferenceDataTableData.setup

    expect(report).to be_present
    expect(report).to have_attributes(
      report_type: 'report',
      item_type: 'reference-data'
    )
  end

  it 'does not duplicate the report when run more than once' do
    Seeds::ReportReferenceDataTableData.setup

    expect { Seeds::ReportReferenceDataTableData.setup }
      .not_to(change { Report.where(short_name: 'table_data', item_type: 'reference-data').count })
  end

  it 'persists the supported view and column options' do
    Seeds::ReportReferenceDataTableData.setup

    options = YAML.safe_load(report.options)
    expect(options['view_options']).to include(
      'show_column_comments' => true,
      'show_all_booleans_as_checkboxed' => true,
      'show_all_json_as_yaml' => true,
      'auto_submit_on_load' => true
    )
    expect(options.dig('column_options', 'show_as', '[link]')).to eq('embedded_block')
  end
end
