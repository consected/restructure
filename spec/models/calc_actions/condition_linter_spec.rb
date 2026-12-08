# frozen_string_literal: true

# Verifies that CalcActions::ConditionLinter reports problems that would otherwise only fail at runtime,
# including empty table blocks, and that valid configurations produce no notices.
# Each check has valid and invalid examples, including latest-record field references. Notices are { path:, message: } warnings.
require 'rails_helper'

RSpec.describe CalcActions::ConditionLinter, type: :model do
  def lint(condition, mode: :condition, model_class: Master, implied_no_masters: false, perspective: false)
    described_class.new(condition:, path: 'options.default.showable_if', model_class:, mode:,
                        implied_no_masters:, perspective:).lint
  end

  # The offending path or message must name the problem, so administrators can find it
  def expect_notice(condition, mentioning:, **)
    notices = lint(condition, **)

    expect(notices).not_to be_empty
    expect(notices).to all(include(:path, :message))
    expect(notices.map { |n| "#{n[:path]} #{n[:message]}" }).to include(a_string_including(mentioning))
  end

  def expect_clean(condition, **)
    expect(lint(condition, **)).to be_empty
  end

  def associated_reference(value)
    { all: { player_infos: { birth_date: { associated_with: value } } } }
  end

  describe 'top-level keys' do
    it 'accepts selection types with suffixes, always, never and shortcuts' do
      expect_clean({ all: { addresses: { city: 'portland' } } })
      expect_clean({ all_2: { addresses: { city: 'portland' } }, not_any_cancelled: { addresses: { city: 'x' } } })
      expect_clean(
        { any: { all_1: { activity_log__player_contact_phones: { id: 1, select_who: 'return_value' } } } }
      )
      expect_clean({ always: true })
      expect_clean({ has_created_activity: 'primary' })
    end

    it 'rejects unrecognized top-level keys' do
      expect_notice({ contains: { addresses: { city: 'portland' } } }, mentioning: 'contains')
    end

    it 'rejects a table at the top level of a condition, which the runtime cannot evaluate' do
      expect_notice({ addresses: { city: 'portland' } }, mentioning: 'addresses')
    end

    it 'allows a table at the top level of a value configuration' do
      expect_clean({ addresses: { city: 'portland', zip: 'return_value' } }, mode: :value)
    end
  end

  describe 'record sources (tables)' do
    it 'accepts special sources, masters, users and associations of masters' do
      expect_clean({ all: { masters: {}, users: { email: { user: 'email' } }, this: { id: 1 } } })
      expect_clean({ all: { activity_log__player_contact_phones: { select_who: 'user' } } })
      expect_clean({ all: { player_infos_item_flags: { item_id: { this: 'id' } } } })
    end

    it 'rejects tables that are neither associations of masters nor no_masters resources' do
      expect_notice({ all: { missing_association: { id: 1 } } }, mentioning: 'missing_association')
    end

    it 'retains the original notice for a bare table keyed under a field' do
      filtered_table_condition = {
        all: { player_infos: { birth_date: { addresses: { zip: '02115' } } } }
      }
      scalar_table_condition = {
        all: { player_infos: { birth_date: { player_infos: :birth_date } } }
      }

      expect_notice(filtered_table_condition, mentioning: 'table under a field')
      expect_notice(scalar_table_condition, mentioning: 'table under a field')
    end

    it 'accepts scalar field comparisons only through associated_with' do
      expect_clean(associated_reference({ player_infos: :birth_date }))
    end

    it 'reports unknown resources and fields in associated_with comparisons' do
      expect_notice(associated_reference({ missing_resource: :birth_date }), mentioning: 'missing_resource')
      expect_notice(associated_reference({ player_infos: :missing_field }), mentioning: 'missing_field')
    end

    it 'accepts filtered field comparisons with scalar or array filters' do
      filtered_reference = { addresses: { rank: 10, source: %w[nflpa ncaa], city: 'return_value' } }
      expect_clean(associated_reference(filtered_reference))
      expect_clean(associated_reference({ addresses: { rank: [10, 20], city: 'return_value_list' } }))
    end

    it 'validates exactly one return directive, filters and return fields' do
      expect_notice(associated_reference({ addresses: { rank: 10 } }),
                    mentioning: 'exactly one return_value or return_value_list')
      expect_notice(associated_reference({ addresses: { city: 'return_value', rank: 'return_value_list' } }),
                    mentioning: 'exactly one return_value or return_value_list')
      expect_notice(associated_reference({ addresses: { missing_filter: 'x', city: 'return_value' } }),
                    mentioning: 'missing_filter')
      expect_notice(associated_reference({ addresses: { missing_return: 'return_value' } }),
                    mentioning: 'missing_return')
      expect_notice(associated_reference({ addresses: { city: { nested: 'x' }, rank: 'return_value' } }),
                    mentioning: 'filter')
    end

    it 'requires one associated resource and a master association' do
      expect_notice(associated_reference({}), mentioning: 'exactly one resource')
      expect_notice(associated_reference({ player_infos: :birth_date, addresses: :city }),
                    mentioning: 'exactly one resource')
      expect_notice(associated_reference({ users: :email }), mentioning: 'association of masters')
    end

    it 'still accepts nested selection blocks and plain field values' do
      expect_clean(
        { all: { player_infos: { birth_date: { not_any: { addresses: { zip: '1' } } } } } }, mode: :value
      )
      expect_clean({ all: { player_infos: { first_name: { condition: '=', value: 'a' } } } })
    end

    it 'does not reinterpret other reference keys as associated_with' do
      expect_clean({ all: { player_infos: { first_name: { this_references: 'id' } } } })
      expect_clean({ all: { player_infos: { first_name: { this: 'id' } } } })
      expect_clean({ all: { player_infos: { first_name: { user: 'email' } } } })
      expect_clean({ all: { player_infos: { first_name: { lookup: { addresses: { city: 'return_value' } } } } } })
      condition = {
        all: {
          player_infos: {
            id: {
              ids_referencing: {
                target: { addresses: { city: 'Portland' } },
                from: { addresses: { id: 'return_all_results' } }
              }
            }
          }
        }
      }
      expect_clean(condition)
    end

    it 'rejects reserved keys used as record sources' do
      expect_notice({ all: { this_references: { id: 1 } } }, mentioning: 'this_references')
    end
  end

  describe 'empty table blocks' do
    it 'flags an empty joined table in condition and value modes' do
      condition = { all: { addresses: {} } }

      expect_notice(condition, mentioning: 'addresses')
      expect_notice(condition, mentioning: 'addresses', mode: :value)
      expect(lint(condition).pluck(:message).join)
        .to include('has no field conditions', 'add conditions or remove it')
    end

    it 'flags an empty table even when no_masters would otherwise use another table as its base' do
      expect_notice({ all: { no_masters: {}, addresses: {}, player_contacts: { data: 'x' } } },
                    mentioning: 'addresses', mode: :value)
    end

    it 'flags empty masters when it is the no_masters base' do
      expect_notice({ all: { no_masters: {}, masters: {} } }, mentioning: 'needs a table', mode: :value)
    end

    it 'flags masters with only invalid_error_message when it is the no_masters base' do
      expect_notice({ all: { no_masters: {}, masters: { invalid_error_message: 'x' } } },
                    mentioning: 'needs a table', mode: :value)
    end

    it 'keeps empty masters clean when another table is the no_masters base' do
      expect_clean({ all: { no_masters: {}, masters: {}, addresses: { city: 'portland' } } })
    end

    it 'flags a table whose only key is invalid_error_message' do
      expect_notice({ all: { addresses: { invalid_error_message: 'x' } } }, mentioning: 'addresses')
    end

    it 'keeps an unrestricted masters scope clean when no_masters is absent' do
      expect_clean({ all: { masters: {} } })
    end

    it 'keeps masters and non-empty joined tables clean' do
      expect_clean({ all: { masters: {}, addresses: { city: 'portland' } } })
    end

    it 'flags an empty users table because it is a query source' do
      expect_notice({ all: { users: {} } }, mentioning: 'users')
    end

    it 'leaves empty non-join sources alone' do
      expect_clean({ all: { this: {}, user: {} } })
    end
  end

  describe 'no_masters base table' do
    def redcap_survey_record_class
      Class.new do
        def self.attribute_names = %w[redcap_survey_identifier]
      end
    end

    def redcap_survey_masters_condition
      { all: { no_masters: {}, masters: { msid: { this: 'redcap_survey_identifier' }, id: 'return_value' } } }
    end

    it 'accepts a known resource as the base table' do
      expect_clean({ all: { no_masters: {}, addresses: { city: 'portland' } } })
    end

    # At runtime masters is kept as a join table, and no_masters makes it the base table (Master.all)
    it 'accepts masters as the base table when it is listed after no_masters' do
      expect_clean({ all: { no_masters: {}, masters: { msid: 'x', id: 'return_value' } } })
    end

    # The record being linted holds redcap_survey_identifier, as in a Redcap dynamic model
    it 'accepts masters as the base table in a condition with a this reference' do
      expect_clean(redcap_survey_masters_condition, model_class: redcap_survey_record_class)
    end

    it 'accepts masters as the base table in a value configuration with a this reference' do
      expect_clean(redcap_survey_masters_condition, mode: :value, model_class: redcap_survey_record_class)
    end

    # A perspective returns activity log ids from its base table, so masters can not be its base
    it 'rejects masters as the base table of a perspective' do
      expect_notice({ no_masters: {}, masters: { msid: 'x', id: 'return_value' } },
                    mentioning: 'needs a table', mode: :value, perspective: true)
    end

    it 'describes a perspective without a resource base, when no_masters was implied by the perspective' do
      expect_notice({ no_masters: {}, masters: { msid: 'x', id: 'return_value' } },
                    mentioning: 'a perspective conditional_calculation needs a resource',
                    mode: :value, implied_no_masters: true, perspective: true)
    end

    it 'rejects a scalar comparison to a resource that is not a master association' do
      condition = {
        all: {
          no_masters: {},
          orphan_resources: {
            city: { associated_with: { orphan_resources: :city } }
          }
        }
      }
      linter = described_class.new(condition:, path: 'options.default.showable_if', model_class: Master, mode: :value)
      address_resource = Resources::Models.find_by(resource_name: :addresses)
      orphan_resource = address_resource.merge(resource_name: :orphan_resources, table_name: 'orphan_resources')
      allow(linter).to receive(:resource_for).and_wrap_original do |original, table|
        table.to_sym == :orphan_resources ? orphan_resource : original.call(table)
      end

      notices = linter.lint
      expect(notices.pluck(:message).join)
        .to include("'orphan_resources' is not an association of masters")
    end

    it 'rejects an unknown base table' do
      expect_notice({ all: { no_masters: {}, missing_base_table: { id: 1 } } }, mentioning: 'missing_base_table')
    end

    it 'locates an unknown base table at the table itself, which is part of the configuration' do
      notices = lint({ all: { no_masters: {}, missing_base_table: { id: 1 } } })

      expect(notices).to contain_exactly(a_hash_including(
                                           path_keys: %w[options default showable_if all missing_base_table]
                                         ))
    end

    it 'rejects no_masters without any table to act as the base' do
      expect_notice({ all: { no_masters: {} } }, mentioning: 'no_masters')
    end

    it 'locates no_masters without a base table at the block that holds it' do
      notices = lint({ all: { no_masters: {} } })

      expect(notices).to contain_exactly(a_hash_including(path_keys: %w[options default showable_if all]))
    end
  end

  # A page layout perspective conditional_calculation has no_masters: {} injected at runtime, so the admin may not
  # have written it. The messages must then describe the perspective, rather than refer to no_masters.
  describe 'no_masters implied by a perspective' do
    let(:unknown_base) { { no_masters: {}, activity_log__somethins: { 'do nothing': true } } }

    def messages(notices) = notices.map { |notice| notice[:message] }

    it 'describes the perspective base without mentioning no_masters when the perspective implied it' do
      notices = lint(unknown_base, mode: :value, implied_no_masters: true)

      expect(messages(notices)).to contain_exactly(
        "'activity_log__somethins' is not a known resource. A perspective conditional_calculation must start " \
        'from an activity log, dynamic model or other resource'
      )
    end

    it 'keeps the no_masters wording when the admin wrote no_masters' do
      notices = lint(unknown_base, mode: :value)

      expect(messages(notices)).to contain_exactly(
        "'activity_log__somethins' is not a known resource to use as the base of a no_masters: {} query"
      )
    end

    it 'says an empty perspective needs a resource, without mentioning no_masters, when the perspective implied it' do
      notices = lint({ no_masters: {} }, mode: :value, implied_no_masters: true)

      expect(messages(notices)).to contain_exactly(a_string_including('needs a resource'))
      expect(messages(notices).join).not_to include('no_masters')
    end

    it 'keeps the no_masters wording for an empty no_masters block that the admin wrote' do
      notices = lint({ no_masters: {} }, mode: :value)

      expect(messages(notices)).to contain_exactly(a_string_including('no_masters: {} needs a table'))
    end

    it 'applies the implied wording only to the perspective block, not to a no_masters the admin wrote within it' do
      condition = { no_masters: {}, addresses: { city: 'portland' }, all: { no_masters: {} } }
      notices = lint(condition, mode: :value, implied_no_masters: true)

      expect(notices).to contain_exactly(a_hash_including(
                                           path_keys: %w[options default showable_if all],
                                           message: a_string_including('no_masters: {} needs a table')
                                         ))
    end
  end

  describe 'field names' do
    it 'accepts fields known to the associated model and to this record' do
      expect_clean({ all: { addresses: { city: 'portland', zip: '12345' } } })
      expect_clean({ all: { this: { id: 1, created_at: { condition: 'IS NOT NULL' } } } })
    end

    it 'rejects fields that are not known to the associated model' do
      expect_notice({ all: { addresses: { field_that_does_not_exist: 'x' } } }, mentioning: 'field_that_does_not_exist')
    end

    it 'rejects fields that are not known to this record' do
      expect_notice({ all: { this: { field_that_does_not_exist: 'x' } } }, mentioning: 'field_that_does_not_exist')
    end

    it 'does not check the return pseudo-field or special fields' do
      expect_clean({ all: { addresses: { city: 'portland', return: 'return_result' } } })
      expect_clean({ all: { addresses: { return_constant: 'x' } } })
      expect_clean({ all: { addresses: { exists: true } } })
    end

    it 'accepts protocol, sub process and protocol event names on tracker_history' do
      expect_clean({ all: { no_masters: {}, tracker_history: { protocol_name: 'P1', sub_process_name: 'Information',
                                                               protocol_event_name: 'Error' } } })
    end

    it 'does not accept protocol, sub process or protocol event names on other tables' do
      expect_notice({ all: { no_masters: {}, addresses: { protocol_name: 'P1' } } }, mentioning: 'protocol_name')
      expect_notice({ all: { addresses: { sub_process_name: 'Information' } } }, mentioning: 'sub_process_name')
      expect_notice({ all: { no_masters: {}, addresses: { protocol_event_name: 'Error' } } },
                    mentioning: 'protocol_event_name')
    end

    it 'checks the field name when the value is a return keyword' do
      expect_notice({ all: { addresses: { city_typo: 'return_value' } } }, mentioning: 'city_typo', mode: :value)
      expect_notice({ all: { masters: { mssid: 'return_value' } } }, mentioning: 'mssid', mode: :value)
      expect_notice({ all: { this: { field_that_does_not_exist: 'return_value' } } },
                    mentioning: 'field_that_does_not_exist', mode: :value)
    end

    it 'accepts a return keyword for a field known to the model' do
      expect_clean({ all: { addresses: { city: 'return_value' } } }, mode: :value)
      expect_clean({ all: { masters: { msid: 'return_value' } } }, mode: :value)
    end

    it 'does not check fields of record sources whose model is only known at runtime' do
      expect_clean({ all: { referring_record: { select_who: 'user' } } })
    end
  end

  describe 'selection-like field names' do
    it 'checks actual fields beginning with all, any or anything instead of treating them as selections' do
      model_class = Class.new do
        def self.attribute_names = %w[anything all_day allergies]
      end

      expect_clean({ all: { this: { anything: 'x', all_day: 'y', allergies: 'z' } } }, model_class:)
    end
  end

  describe 'operators' do
    it 'accepts database operators on database tables' do
      expect_clean({ all: { addresses: { city: { condition: 'ILIKE', value: 'PORT%' } } } })
    end

    it 'accepts in-memory operators on this record' do
      expect_clean({ all: { this: { id: { condition: '==', value: 1 } } } })
      expect_clean({ all: { this: { id: { condition: 'in?', value: [1, 2] } } } })
    end

    it 'rejects in-memory-only operators on database tables' do
      expect_notice({ all: { addresses: { city: { condition: '==', value: 'Portland' } } } },
                    mentioning: '==')
    end

    it 'rejects database-only operators on this record' do
      expect_notice({ all: { this: { id: { condition: 'LIKE', value: '1%' } } } }, mentioning: 'LIKE')
    end

    it 'rejects unknown operators' do
      expect_notice({ all: { addresses: { city: { condition: 'approx', value: 'x' } } } }, mentioning: 'approx')
    end

    it 'requires a value for binary and array operators' do
      expect_notice({ all: { addresses: { city: { condition: '= ANY' } } } }, mentioning: 'city')
      expect_clean({ all: { addresses: { city: { condition: '= ANY', value: ['Portland'] } } } })
    end

    it 'allows unary operators without a value' do
      expect_clean({ all: { addresses: { city: { condition: 'IS NOT NULL' } } } })
    end

    it 'rejects an unsupported operator once, without also requiring a value' do
      notices = lint({ all: { this: { id: { condition: 'NOT NULL' } } } })

      expect(notices.length).to eq(1)
      expect(notices.first[:message]).to include("condition 'NOT NULL' is not supported")
    end

    it 'rejects a top-level this: key, which has no selection type' do
      expect_notice({ this: { id: 1 } }, mentioning: 'this')
    end

    it 'rejects unrecognized keys alongside a condition, such as a typo' do
      expect_notice({ all: { addresses: { city: { condition: '=', valu: 'x' } } } }, mentioning: 'valu')
    end
  end

  describe 'return flags' do
    it 'accepts a single return flag alongside a condition' do
      expect_clean({ all: { addresses: { city: { condition: 'IS NOT NULL', return_value: true } } } })
    end

    it 'rejects more than one return flag' do
      expect_notice(
        { all: { addresses: { city: { condition: 'IS NOT NULL', return_value: true, return_result: true } } } },
        mentioning: 'city'
      )
    end

    it 'rejects a return flag without a condition' do
      expect_notice({ all: { addresses: { city: { return_value: true } } } }, mentioning: 'return_value')
    end
  end

  describe 'return keywords' do
    it 'accepts the return keywords' do
      expect_clean({ all: { addresses: { city: 'return_value_list' } } }, mode: :value)
    end

    it 'accepts literal values that start with return_ but are not close to a return keyword' do
      expect_clean({ all: { addresses: { city: 'return_call' } } })
      expect_clean({ all: { addresses: { city: 'return_call' } } }, mode: :value)
      expect_clean({ all: { addresses: { city: 'return_the_whole_database' } } }, mode: :value)
    end

    it 'warns about a likely typo of a return keyword' do
      %w[return_val return_results return_values retrun_value].each do |typo|
        expect_notice({ all: { addresses: { city: typo } } }, mentioning: typo, mode: :value)
      end
    end
  end

  describe 'calculate' do
    it 'accepts supported functions over attributes of this record' do
      expect_clean({ all: { this: { calculate: { count_not_null: { attributes: %i[id created_at] } } } } },
                   mode: :value)
    end

    it 'rejects unsupported calculate functions' do
      expect_notice({ all: { this: { calculate: { median: { attributes: %i[id created_at] } } } } },
                    mentioning: 'median', mode: :value)
    end

    it 'rejects attributes that are not fields of this record' do
      expect_notice({ all: { this: { calculate: { sum: { attributes: %i[not_a_field] } } } } },
                    mentioning: 'not_a_field', mode: :value)
    end
  end

  describe 'validators' do
    it 'accepts known validators' do
      expect_clean({ all: { addresses: { city: { validate: { min_length: 2 } } } } })
    end

    it 'rejects unknown validators' do
      expect_notice({ all: { addresses: { city: { validate: { bogus_validator: 2 } } } } },
                    mentioning: 'bogus_validator')
    end
  end

  describe 'lookup' do
    let(:valid_lookup) do
      { all: { addresses: { zip: { lookup: { all: { masters: {}, addresses: { city: 'Portland', zip: 'return_value' } } } } } } }
    end

    it 'accepts a sub-query returning a value' do
      expect_clean(valid_lookup, mode: :value)
    end

    it 'rejects a lookup that is not a condition hash' do
      expect_notice({ all: { addresses: { zip: { lookup: 'not a condition hash' } } } }, mentioning: 'lookup',
                                                                                         mode: :value)
    end

    it 'rejects a lookup that returns records rather than values' do
      lookup = { all: { addresses: { city: 'Portland', return: 'return_result' } } }
      expect_notice({ all: { addresses: { zip: { lookup: lookup } } } }, mentioning: 'return_result', mode: :value)
    end

    it 'rejects a lookup that requests no return value' do
      lookup = { all: { addresses: { city: 'Portland' } } }
      expect_notice({ all: { addresses: { zip: { lookup: lookup } } } }, mentioning: 'lookup', mode: :value)
    end
  end

  describe 'reference traversal' do
    it 'accepts this_references with an attribute name, or a record type and attribute' do
      expect_clean({ all: { addresses: { id: { this_references: 'id' } } } })
      expect_clean({ all: { addresses: { rank: { this_references: { address: 'rank' } } } } })
    end

    it 'rejects this_references naming more than one record type' do
      expect_notice({ all: { addresses: { rank: { this_references: { address: 'rank', other: 'rank' } } } } },
                    mentioning: 'this_references')
    end

    it 'accepts ids_referencing with a target and a from block returning all results' do
      from = { activity_log__player_contact_phones: { select_who: 'user', return: 'return_all_results' } }
      expect_clean({ all: { addresses: { id: { ids_referencing: { target: { addresses: { city: 'x' } }, from: } } } } })
    end

    it 'rejects ids_referencing without a target' do
      expect_notice({ all: { addresses: { id: { ids_referencing: { from: 'addresses' } } } } },
                    mentioning: 'ids_referencing')
    end

    it 'rejects an ids_referencing from block that does not return all results' do
      from = { addresses: { city: 'x' } }
      expect_notice({ all: { addresses: { id: { ids_referencing: { target: { addresses: { city: 'x' } }, from: } } } } },
                    mentioning: 'return_all_results')
    end
  end

  describe 'database conditions within any and not_any' do
    it 'accepts database conditions directly within an all block' do
      expect_clean({ all: { addresses: { rank: { condition: '>', value: 5 } } } })
    end

    it 'rejects database conditions directly within any or not_any blocks' do
      expect_notice({ any: { addresses: { rank: { condition: '>', value: 5 } } } }, mentioning: '>')
      expect_notice({ not_any: { addresses: { rank: { condition: '>', value: 5 } } } }, mentioning: '>')
    end

    it 'accepts database conditions within an all block nested inside an any block' do
      expect_clean({ any: { all_matching: { addresses: { rank: { condition: '>', value: 5 } } } } })
    end

    it 'accepts in-memory conditions within any blocks' do
      expect_clean({ any: { this: { id: { condition: '>', value: 0 } } } })
    end
  end

  describe 'nested selection types' do
    it 'accepts blocks nested within a block' do
      expect_clean({ all: { addresses: { city: 'portland' }, any_city: { addresses: { city: 'portland' } } } })
    end

    it 'checks nested blocks recursively' do
      expect_notice({ all: { any_city: { missing_nested_table: { id: 1 } } } }, mentioning: 'missing_nested_table')
    end

    it 'accepts a list of blocks for a selection type' do
      expect_clean({ any_matching_address: [{ addresses: { zip: '12345' } }, { addresses: { zip: 'no such zip' } }] })
    end
  end

  describe 'value configurations' do
    it 'lints from the supplied path, so notices identify the configuration location' do
      notices = lint({ all: { missing_value_table: { id: 'return_value' } } },
                     mode: :value)

      expect(notices).not_to be_empty
      expect(notices.map { |n| n[:path].to_s }).to include(a_string_including('missing_value_table'))
    end

    it 'accepts first: style values without a top-level selection type' do
      expect_clean({ addresses: { city: 'portland', zip: 'return_value' } }, mode: :value)
    end

    it 'ignores the object pass-through form used for JSON values' do
      expect_clean({ object: { any: 'value' } }, mode: :value)
    end
  end

  describe 'notice locations' do
    it 'exposes the location as structured path keys, from the top-level key to the offending key' do
      notices = lint({ all: { masters: { mssid: 'x' } } })

      expect(notices).to contain_exactly(a_hash_including(
                                           path_keys: %w[options default showable_if all masters mssid],
                                           path: 'options.default.showable_if.all.masters.mssid'
                                         ))
    end

    it 'keeps list indexes as integers within the path keys' do
      notices = lint({ all: [{ masters: { mssid: 'x' } }, { masters: { mssid: 'y' } }] })

      expect(notices.map { |n| n[:path_keys].last(3) }).to eq([[0, 'masters', 'mssid'], [1, 'masters', 'mssid']])
    end

    it 'keeps the location out of the message, which states only the problem' do
      notices = lint({ all: { masters: { mssid: 'x' } } })

      expect(notices.first[:message]).to include("'mssid' is not a field of")
      expect(notices.first[:message]).not_to include('options.default')
    end

    it 'accepts the prefix path as structured path keys' do
      notices = described_class.new(condition: { all: { masters: { mssid: 'x' } } },
                                    path: %w[default creatable_if], model_class: Master).lint

      expect(notices).to contain_exactly(a_hash_including(
                                           path_keys: %w[default creatable_if all masters mssid]
                                         ))
    end
  end

  describe 'robustness' do
    it 'reports a condition that is not a hash' do
      expect_notice('not a hash', mentioning: 'Hash')
    end

    it 'reports nothing for an absent condition' do
      expect_clean(nil)
    end
  end
end
