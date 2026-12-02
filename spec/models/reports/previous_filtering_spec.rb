# frozen_string_literal: true

# Purpose: Specs demonstrating the :filter_previous and :ids_filter_previous SQL replacements for reports.
#
# A report can filter to the master ids returned by the same user's previous run of a report.
# - :filter_previous - replaced with an inner join against the cached master ids (Reports::PreviousFiltering::FilterPreviousInnerSql)
# - :ids_filter_previous - left in the SQL for the report to reference the cached master ids explicitly
#
# The unit examples cover Reports::PreviousFiltering#substitute_filter_previous directly.
# The end-to-end examples run a report through Reports::Runner#run, as the reports controller does,
# to show whether the filter is applied to the results.

require 'rails_helper'

RSpec.describe Reports::PreviousFiltering, type: :model do
  include MasterSupport
  include ModelSupport

  before(:each) do
    create_admin
    create_user
  end

  let(:report) do
    r = Report.new(name: "Previous Filtering Report #{SecureRandom.hex(4)}", sql: sql, search_attrs: '')
    r.current_user = @user
    r
  end

  let(:runner) { Reports::Runner.new(report) }
  let(:filtering) { runner.previous_filtering }

  describe '#substitute_filter_previous' do
    let(:sql) { 'select t.master_id from (select id master_id from masters) t :filter_previous' }

    context 'when the user requests filtering and previous master ids are cached' do
      before do
        filtering.requested = true
        filtering.write_filtering_ids [11, 13]
      end

      it 'replaces :filter_previous with an inner join limited to the cached master ids' do
        result = filtering.substitute_filter_previous(sql)

        expect(result).to include('inner join (')
        expect(result).to include('select id master_id from masters where id in (11,13)')
        expect(result).to include('using(master_id)')
        expect(result).not_to include(':filter_previous')
      end

      it 'flags that the SQL requests filtering so the results can be stored for later filtering' do
        filtering.substitute_filter_previous(sql)

        expect(filtering.sql_requests_filtering).to be true
      end
    end

    context 'when the SQL uses :ids_filter_previous' do
      let(:sql) { 'select t.master_id from (select id master_id from masters) t where t.master_id in (:ids_filter_previous)' }

      before do
        filtering.requested = true
        filtering.write_filtering_ids [11, 13]
      end

      it 'leaves :ids_filter_previous in the SQL so the report can bind the cached ids explicitly' do
        result = filtering.substitute_filter_previous(sql)

        expect(result).to include(':ids_filter_previous')
        expect(result).not_to include('inner join (')
      end

      it 'flags that the SQL requests filtering' do
        filtering.substitute_filter_previous(sql)

        expect(filtering.sql_requests_filtering).to be true
      end
    end

    context 'when the user does not request filtering' do
      before do
        filtering.requested = false
        filtering.write_filtering_ids [11, 13]
      end

      it 'removes :filter_previous without adding a join' do
        result = filtering.substitute_filter_previous(sql)

        expect(result).not_to include('inner join')
        expect(result).not_to include(':filter_previous')
      end
    end

    context 'when there is no current user (admin running the report)' do
      before do
        report.current_user = nil
        filtering.write_filtering_ids [11, 13]
      end

      it 'removes :filter_previous without adding a join' do
        filtering.requested = true
        result = filtering.substitute_filter_previous(sql)

        expect(result).not_to include('inner join')
        expect(result).not_to include(':filter_previous')
      end
    end

    context 'when no previous master ids are cached' do
      before do
        filtering.requested = true
      end

      it 'removes :filter_previous without adding a join' do
        result = filtering.substitute_filter_previous(sql)

        expect(result).not_to include('inner join')
        expect(result).not_to include(':filter_previous')
      end
    end
  end

  describe '#ids_filter_previous_value' do
    let(:sql) { 'select :ids_filter_previous' }

    it 'is NULL when filtering is not requested' do
      filtering.requested = false
      filtering.write_filtering_ids [11, 13]

      expect(filtering.ids_filter_previous_value).to be_nil
    end

    it 'is NULL when there is no current user' do
      report.current_user = nil
      filtering.requested = true
      filtering.write_filtering_ids [11, 13]

      expect(filtering.ids_filter_previous_value).to be_nil
    end

    it 'is the list of previous ids when requested' do
      filtering.requested = true
      filtering.write_filtering_ids [11, 13]

      expect(filtering.ids_filter_previous_value).to eq([11, 13])
    end

    it 'is not NULL when requested and the previous results are empty' do
      filtering.requested = true
      filtering.write_filtering_ids []

      expect(filtering.ids_filter_previous_value).to be_present
    end

    it 'is not NULL when requested and no previous ids were stored' do
      filtering.requested = true

      expect(filtering.ids_filter_previous_value).to be_present
    end
  end

  describe 'running a report with filtering' do
    let!(:master_a) { create_master }
    let!(:master_b) { create_master }
    let!(:master_c) { create_master }

    # Previous run of the report returned master_a and master_c
    before do
      Reports::PreviousFiltering.new(Reports::Runner.new(report)).write_filtering_ids [master_a.id, master_c.id]
    end

    def master_ids_from(results)
      results.to_a.pluck('master_id')
    end

    context 'with :filter_previous in the SQL' do
      let(:sql) do
        'select t.master_id from (select id master_id from masters) t :filter_previous order by t.master_id'
      end

      it 'returns only the previously returned masters when filtering is requested' do
        results = Reports::Runner.new(report).run({ _filter_previous_: 'true' })

        expect(master_ids_from(results)).to eq([master_a.id, master_c.id])
      end

      it 'returns all masters when filtering is not requested' do
        results = Reports::Runner.new(report).run({})

        expect(master_ids_from(results)).to include(master_a.id, master_b.id, master_c.id)
      end
    end

    context 'with :ids_filter_previous in the SQL' do
      let(:sql) do
        'select t.master_id from (select id master_id from masters) t ' \
          'where t.master_id in (:ids_filter_previous) order by t.master_id'
      end

      it 'returns only the previously returned masters when filtering is requested' do
        results = Reports::Runner.new(report).run({ _filter_previous_: 'true' })

        expect(master_ids_from(results)).to eq([master_a.id, master_c.id])
      end

      it 'returns no rows when filtering is requested and the previous results are empty' do
        Reports::PreviousFiltering.new(Reports::Runner.new(report)).write_filtering_ids []

        results = Reports::Runner.new(report).run({ _filter_previous_: 'true' })

        expect(master_ids_from(results)).to be_empty
      end

      it 'binds :ids_filter_previous to NULL, so no rows match, when filtering is not requested' do
        results = Reports::Runner.new(report).run({})

        expect(master_ids_from(results)).to be_empty
      end
    end

    context 'with :ids_filter_previous wrapped in an is null check (documented form)' do
      let(:sql) do
        'select t.master_id from (select id master_id from masters) t ' \
          'where (:ids_filter_previous) is null or t.master_id in (:ids_filter_previous) order by t.master_id'
      end

      it 'returns only the previously returned masters when filtering is requested' do
        results = Reports::Runner.new(report).run({ _filter_previous_: 'true' })

        expect(master_ids_from(results)).to eq([master_a.id, master_c.id])
      end

      it 'returns no rows when filtering is requested and the previous results are empty' do
        Reports::PreviousFiltering.new(Reports::Runner.new(report)).write_filtering_ids []

        results = Reports::Runner.new(report).run({ _filter_previous_: 'true' })

        expect(master_ids_from(results)).to be_empty
      end

      it 'returns all masters when filtering is not requested' do
        results = Reports::Runner.new(report).run({})

        expect(master_ids_from(results)).to include(master_a.id, master_b.id, master_c.id)
      end
    end
  end
end
