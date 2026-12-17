# frozen_string_literal: true

# Tests that the migration generated for a dynamic model installs the saved view_sql and table
# comment exactly. The generated migration embeds both values in Ruby source, so backslash
# escapes and interpolation syntax must not be interpreted when the migration loads.
require 'rails_helper'

RSpec.describe Admin::MigrationGenerator, type: :model do
  # Evaluates the generated set-attributes content and records the values it assigns
  def evaluate_set_attribs(generator)
    recorder = Class.new do
      attr_reader :attrs

      def initialize
        @attrs = {}
      end

      def method_missing(name, *args)
        return super unless name.end_with?('=')

        @attrs[name.to_s.chomp('=').to_sym] = args.first
      end

      def respond_to_missing?(name, include_private = false)
        name.end_with?('=') || super
      end
    end.new

    recorder.instance_eval(generator.migration_set_attribs)
    recorder.attrs
  end

  def generator_with_view_sql(view_sql)
    described_class.new('dynamic_test', table_name: 'view_sql_test_recs', class_name: 'ViewSqlTestRec',
                                        all_implementation_fields: [], view_sql: view_sql,
                                        resource_type: :dynamic_model)
  end

  it 'installs backslash sequences in view_sql exactly as saved' do
    view_sql = "select '\\\\root' as path;"

    attrs = evaluate_set_attribs(generator_with_view_sql(view_sql))

    expect(attrs[:view_sql].chomp).to eq(view_sql)
  end

  it 'installs single backslash sequences in view_sql exactly as saved' do
    view_sql = "select * from t where t ~ 'A test \\(from Phil\\)';"

    attrs = evaluate_set_attribs(generator_with_view_sql(view_sql))

    expect(attrs[:view_sql].chomp).to eq(view_sql)
  end

  it 'stores a table comment containing interpolation syntax as text' do
    table_comment = "Count of \#{1 + 1} rows, path \\root \"quoted\""
    generator = described_class.new('dynamic_test', table_name: 'view_sql_test_recs', class_name: 'ViewSqlTestRec',
                                                    all_implementation_fields: [],
                                                    table_comments: { table: table_comment },
                                                    resource_type: :dynamic_model)

    attrs = evaluate_set_attribs(generator)

    expect(attrs[:table_comment]).to eq(table_comment)
  end

  it 'stores a table name containing a single quote as data' do
    table_name = "it's_recs"
    generator = described_class.new('dynamic_test', table_name:, class_name: 'ItsRec',
                                                    all_implementation_fields: [], resource_type: :dynamic_model)

    attrs = evaluate_set_attribs(generator)

    expect(attrs[:table_name]).to eq(table_name)
  end

  it 'stores field names containing spaces or brackets as symbols' do
    fields = ['name', 'other field', 'a]b']
    generator = described_class.new('dynamic_test', table_name: 'view_sql_test_recs', class_name: 'ViewSqlTestRec',
                                                    all_implementation_fields: fields, resource_type: :dynamic_model)

    attrs = evaluate_set_attribs(generator)

    expect(attrs[:fields]).to eq([:name, :'other field', :'a]b'])
  end
end
