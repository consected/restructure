# frozen_string_literal: true

# Tests that OptionConfigs::ExtraOptions.include_libraries keeps backslashes in library
# content unchanged when it expands a `# @library cat name` directive. Library SQL such as
# a view_sql regular expression must reach the parsed options exactly as it was saved.
require 'rails_helper'

RSpec.describe 'OptionConfigs::ExtraOptions.include_libraries backslash handling', type: :model do
  let(:described) { OptionConfigs::ExtraOptions }

  it 'preserves double-backslash sequences from library content' do
    lib_body = "view_sql: |\n  select * from t where t ~ 'A test \\\\(from Phil\\\\)'\n"
    allow(Admin::ConfigLibrary).to receive(:content_named)
      .with('cat', 'lib', format: :yaml).and_return(lib_body)

    result = described.include_libraries("# @library cat lib\ntop: level")

    expect(result).to include(lib_body)
  end
end
