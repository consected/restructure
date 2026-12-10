# frozen_string_literal: true

require 'rails_helper'

# Covers parsing and validation of multi editable choices values submitted as YAML.
RSpec.describe Dynamic::FieldEditAs::MultiEditableChoices, type: :model do
  describe '.persistable_value' do
    it 'returns an empty array for an empty YAML list' do
      expect(described_class.persistable_value("[]\n")).to eq([])
    end

    it 'stores numeric YAML list items as strings' do
      expect(described_class.persistable_value("- 1\n- 2.5\n")).to eq([%w[1 1], %w[2.5 2.5]])
    end

    it 'raises FphsException when the first list item is null' do
      expect { described_class.persistable_value("- \n- a\n") }.to raise_error(
        FphsException,
        /multi_editable_choices/
      )
    end

    it 'stores numbers as strings in a list mixing strings and numbers' do
      expect(described_class.persistable_value("- a\n- 1\n")).to eq([%w[a a], %w[1 1]])
    end

    it 'stores an array item as a [key, value] pair' do
      expect(described_class.persistable_value("- [a, 1]\n- [b, 2]\n")).to eq([%w[a 1], %w[b 2]])
    end

    it 'stores a one-element array item as a pair of the same value' do
      expect(described_class.persistable_value("- [a]\n")).to eq([%w[a a]])
    end

    it 'stores array items with quoted values as pairs' do
      expect(described_class.persistable_value("- [\"a\",\"1\"]\n- [\"a\",\"1\"]\n")).to eq([%w[a 1], %w[a 1]])
    end

    [
      ['an unquoted date item, which safe_load rejects', "- 2026-01-01\n"],
      ['a symbol item, which safe_load rejects', "- :sym\n"],
      ['malformed YAML', "- a: [\n"],
      ['a nested array inside an array item', "- [a, [b]]\n"],
      ['an array item with three elements', "- [a, b, c]\n"]
    ].each do |description, yaml|
      it "raises FphsException for #{description}" do
        expect { described_class.persistable_value(yaml) }.to raise_error(
          FphsException,
          /multi_editable_choices/
        )
      end
    end

    it 'stores boolean list items as strings, so they can be saved to a string array' do
      expect(described_class.persistable_value("- true\n- false\n")).to eq([%w[true true], %w[false false]])
    end

    it 'stores boolean values inside an array item as strings' do
      expect(described_class.persistable_value("- [a, true]\n")).to eq([%w[a true]])
    end

    it 'pairs string list items with themselves' do
      expect(described_class.persistable_value("- a\n- b\n")).to eq([%w[a a], %w[b b]])
    end

    it "returns a hash's pairs" do
      expect(described_class.persistable_value("a: b\n")).to eq([%w[a b]])
    end

    it 'returns nil for blank input' do
      expect(described_class.persistable_value(nil)).to be_nil
      expect(described_class.persistable_value('')).to be_nil
    end
  end
end
