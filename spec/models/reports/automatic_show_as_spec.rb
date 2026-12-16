# frozen_string_literal: true

# Reports::AutomaticShowAs Spec
#
# Multi editable fields are shown as lists in report results and in the response to an edit. The automatic show_as
# comes from the field's edit_as field_type when one is set, and otherwise from the column name prefix, as the edit
# form matches these fields.
#
# Test Coverage:
# - an edit_as field_type, or a multi_editable_list_ / multi_editable_choices_ column name, gets its own show_as
# - an explicit field_type for another field type takes precedence over the name
# - other column names, and names that only contain the prefix text, get none

require 'rails_helper'

RSpec.describe Reports::AutomaticShowAs do
  let(:view_options) { nil }

  it 'shows a multi_editable_list_ column as a multi editable list' do
    expect(described_class.for_value(view_options, 'text', %w[one two], column_name: 'multi_editable_list_tags'))
      .to eq 'multi_editable_list'
  end

  it 'shows a multi_editable_choices_ column as multi editable choices' do
    expect(described_class.for_value(view_options, 'text', [%w[a A]], column_name: 'multi_editable_choices_fruit'))
      .to eq 'multi_editable_choices'
  end

  it 'applies no automatic show_as to other columns, or to a name without the field prefix' do
    expect(described_class.for_value(view_options, 'text', %w[one], column_name: 'notes')).to be_nil
    expect(described_class.for_value(view_options, 'text', %w[one], column_name: 'multi_editable_list')).to be_nil
    expect(described_class.for_value(view_options, 'text', %w[one], column_name: 'my_multi_editable_list_x')).to be_nil
  end

  it 'uses an edit_as field_type to find multi editable fields, whatever the column name' do
    expect(described_class.for_value(view_options, 'text', [%w[a A]],
                                     column_name: 'multi_editable_choices', field_type: 'multi_editable_choices_test'))
      .to eq 'multi_editable_choices'
  end

  it 'does not treat a field with a different edit_as field_type as multi editable, even with a matching name' do
    expect(described_class.for_value(view_options, 'text', %w[one], column_name: 'multi_editable_list_x',
                                                                    field_type: 'select_records'))
      .to be_nil
  end
end
