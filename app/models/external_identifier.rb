# frozen_string_literal: true

class ExternalIdentifier < ActiveRecord::Base
  include Dynamic::VersionHandler
  include Dynamic::MigrationHandler
  include Dynamic::DefHandler
  include Dynamic::DefGenerator
  include AdminHandler

  DefaultRange = (1..9_999_999_999)
  ReportItemType = 'External ID Usage'
  ReportItemSearchType = 'External ID Search'

  validates :name, presence: { scope: :active, message: "can't be blank" }
  validates :label, presence: { scope: :active, message: "can't be blank" }
  validates :external_id_attribute, presence: { scope: :active, message: "can't be blank" }
  validates :min_id, presence: true, numericality: { greater_than_or_equal_to: 0 }, unless: :alphanumeric?
  validates :max_id, presence: true, numericality: { greater_than_or_equal_to: 0 }, unless: :alphanumeric?
  validate :name_format_correct
  validate :validate_field_names
  validate :config_uniqueness
  validate :id_range_correct
  after_validation :implementation_table_tests
  after_save :generate_usage_reports

  def self.implementation_prefix
    ''
  end

  def self.class_for(field_name)
    e = active.where(external_id_attribute: field_name).first
    return nil unless e

    e.implementation_class
  end

  # Class that implements options functionality
  def self.options_provider
    OptionConfigs::ExternalIdentifierOptions
  end

  def resource_name
    name
  end

  #
  # Include external identifier name checks alongside field-name checks for reserved
  # condition selection prefixes.
  # @return [Array<Hash>] configuration notices
  def reserved_selection_type_notices
    reserved_selection_type_name_configuration_notices + super
  end

  #
  # Build non-blocking configuration notices when an external identifier's name
  # starts with a reserved condition selection prefix.
  # @return [Array<Hash>] configuration notices
  def reserved_selection_type_name_configuration_notices
    prefix = reserved_selection_type_prefix(name)
    return [] unless prefix

    message = "External identifier name \"#{name}\" starts with reserved condition selection prefix \"#{prefix}\". " \
              'It will be interpreted as a condition selection type rather than a field.'

    [OptionConfigs::ConfigErrors.configuration_notice(
      config_obj: self,
      type: :reserved_selection_type_external_identifier_name,
      name:,
      resource_name:,
      config_def: { 'name' => name },
      message:,
      extra_details: {
        external_identifier_name: name,
        reserved_prefix: prefix,
        semantic_validation: true
      }
    )]
  end

  def clear_rails_cache_on_save?
    false
  end

  # Resource name for a single instance of the model
  def resource_item_name
    resource_name.to_s.singularize.to_sym
  end

  def table_name
    name
  end

  def table_name_before_last_save
    name_before_last_save
  end

  def saved_change_to_table_name?
    saved_change_to_name?
  end

  def implementation_model_name
    name.ns_underscore.singularize
  end

  def item_type_name
    implementation_model_name
  end

  def base_route_segments
    model_association_name.to_s
  end

  def base_route_short_name
    model_association_name
  end

  def self.routes_load
    mn = nil

    m = active_model_configurations
    return if m.empty?

    routes = Rails.application.routes
    routes.disable_clear_and_finalize = true
    routes.draw do
      resources :masters, only: %i[show index new create] do
        m.each do |pg|
          mn = pg
          pg_name = mn.base_route_segments

          next if routes.url_helpers.respond_to?("master_#{pg_name}_path")

          Rails.logger.info "Setting up routes for external identifer: #{pg_name}"

          resources pg_name, except: [:destroy]
          get "#{pg_name}/:id/template_config", to: "#{pg_name}#template_config"
        end
      end
    end
  rescue StandardError => e
    Rails.logger.error "Failed to set up routes for external identifier #{mn}: #{e}"
    Rails.logger.error e.short_string_backtrace
  ensure
    routes ||= Rails.application.routes
    routes.disable_clear_and_finalize = false
  end

  def external_id_range
    if min_id && max_id
      min_id..max_id
    else
      DefaultRange
    end
  end

  #
  # Lookup the external identifier report based on its type
  # @param [String] rep_type - one of the possible external ID report types
  # @param [String] item_type - optional item_type to find
  # @return [Report | nil]
  def usage_report(rep_type, item_type = ReportItemType, as_alt_resource_name: nil)
    rep_name = usage_report_name(rep_type)
    short_name = Report.gen_short_name(rep_name)
    arn = Report.alt_resource_name(item_type, short_name)
    res = Report.active.find_by_alt_resource_name(arn, true)
    return res unless as_alt_resource_name

    res&.alt_resource_name
  end

  def usage_report_name(rep_type)
    "#{name.humanize.captionize} #{rep_type}"
  end

  # Set up an association to this class on the Master
  def add_master_association
    logger.debug "Add master association for #{self}"

    return if disabled

    remove_assoc_class('Master', nil, '')

    # Define the association

    if pregenerate_ids
      # Some implementations, like Sage Assignments need a special build,
      # which handles the allocation of an existing item from the table
      # when an instance is created. Within the structure we have,
      # it is necessary to override the master.sage_assignments.build
      # method to ensure everything works as expected
      # Pass the new build method in to make the association build work

      Master.has_many model_association_name.to_sym, inverse_of: :master do
        def build(att = nil)
          master_build_with_next_id proxy_association.owner, att
        end

        def create(att = {})
          obj = master_build_with_next_id proxy_association.owner, att
          obj.save
          obj
        end

        def create!(att = {})
          obj = master_build_with_next_id proxy_association.owner, att
          obj.save!
          obj
        end
      end
    else
      Master.has_many model_association_name.to_sym, inverse_of: :master
    end

    # To facilitate the simple and advanced searches on master records
    # update the master's nested attributes for this model's symbol
    self.class.add_nested_attribute model_association_name.to_sym

    Master.add_alternative_id_method external_id_attribute
  end

  def generate_model
    logger.info(
      <<~END_INTRO
        ---------------------------------------------------------------------------
        ************** GENERATING ExternalIdentifier MODEL #{name} ****************
        ---------------------------------------------------------------------------
      END_INTRO
    )
    klass = Object
    failed = false
    @regenerate = nil

    if ready_to_generate? && !failed
      begin
        definition = self
        definition_id = id
        def_table_name = name
        self.class.definition_cache[definition_id] = self

        got_model = prevent_regenerate_model
        if got_model
          logger.info "Already defined class #{model_class_name}."
          # A reused class may still point at a previous definition record id
          got_model.definition_id = definition_id if got_model.respond_to?(:definition_id=)
          # Re-add the model to the list to pick up new extra log types
          add_model_to_list got_model
          return
        end

        # Main implementation class
        a_new_class = Class.new(Dynamic::ExternalIdentifierBase) do
          class << self
            attr_accessor :definition_id, :def_table_name

            def definition
              ExternalIdentifier.definition_cache[definition_id]
            end
          end

          self.definition_id = definition_id
          # Force the table_name, since it doesn't include external_identifer_ as a prefix, which is the Rails convention for namespaced models
          self.table_name = def_table_name

          # allow views to be used, where a primary key index is not defined, but the
          # integer id field is guaranteed to be unique in the source table.
          self.primary_key = :id
        end

        a_new_controller = Class.new(ExternalIdentifier::ExternalIdentifierController) do
          class << self
            attr_writer :definition
          end

          class << self
            attr_reader :definition
          end

          self.definition = definition
        end

        remove_implementation_class

        res = klass.const_set(model_class_name, a_new_class)
        # Do the include after naming, to ensure the correct names are used during initialization
        res.include UserHandler
        res.include Dynamic::ExternalIdImplementer
        res.include LimitedAccessControl
        apply_encrypted_attributes(res)

        remove_implementation_controller_class
        res2 = klass.const_set(full_implementation_controller_name, a_new_controller)
        res2.include ExternalIdControllerHandler
      rescue StandardError => e
        failed = true
        record_generation_failure(e)
        logger.info "Failure creating an external identifier model definition. #{e.inspect}\n#{e.backtrace.join("\n")}"
        warn "Failure creating an external identifier model definition. #{e.inspect}\n#{e.backtrace.join("\n")}"
      end
    end
    if failed || !ready_to_generate?
      remove_model_from_list
      reset_master_fields
    elsif res
      add_model_to_list res
    end

    reset_master_fields if res

    @regenerate = res
  end

  def update_tracker_events
    return unless label && !disabled

    Tracker.add_record_update_entries tracker_name, current_admin, 'record'
    Classification::Protocol.reset_memos
    # flag items are added when item flag names are added to the list
    # Tracker.add_record_update_entries self.name.singularize, current_admin, 'flag'
  end

  def reset_master_fields
    Master.reset_external_id_matching_fields!
  end

  def implementation_table_tests
    return if name.blank? || external_id_attribute.blank?
    # Invalid names are already reported by validation, and the table lookup would not be meaningful
    return if errors[:name].any? || errors[:external_id_attribute].any?

    return unless Admin::MigrationGenerator.table_or_view_exists?(name) &&
                  !Admin::MigrationGenerator.table_column_names(name).include?(external_id_attribute.to_s)

    raise FphsException,
          "external_id_attribute does not exist as an attribute (named #{external_id_attribute}) in the table #{name}"
  end

  def field_list
    "#{external_id_attribute} #{extra_fields}"
  end

  # Adds errors for an invalid identifier attribute (a single name) or invalid extra fields. The name is the
  # table name, so the shared validate_table_name checks it.
  def validate_field_names
    validate_single_name(:external_id_attribute, external_id_attribute)
    validate_field_name_list(:extra_fields, extra_fields)
  end

  def all_implementation_fields(ignore_errors: true, only_real: false)
    res = field_list_array
    res = res.reject { |f| f.index(/^embedded_report_|^placeholder_/) } if only_real
    res
  rescue StandardError => e
    msg = "all_implementation_fields for external identifier #{id} failed. #{e}"
    Rails.logger.warn msg
    raise FphsException, msg unless ignore_errors
  end

  def id_range_correct
    return if max_id.nil? || min_id.nil?

    errors.add(:max_id, 'must be greater than min id') unless max_id.nil? || (max_id && max_id > min_id)
  end

  # The name format (lowercase, underscored, DB table name) is checked by the shared validate_table_name
  def name_format_correct
    errors.add :name, "must not be #{name}" if ['externals', 'exts'].include?(name.downcase)
    unless name.to_sym == model_association_name
      errors.add :name, 'not acceptable - must be plural and avoid numbers after underscores in names'
    end

    # Unfortunately we have clash in the existing scantrons naming. Ignore this case and work around as necessary.
    if ["#{name.singularize}_id", 'external_id'].include?(external_id_attribute) &&
       name.downcase != 'scantrons'
      errors.add :external_id_attribute,
                 "must not be named #{external_id_attribute} or external_id. " \
                 "Consider using the name '#{name.singularize}_ext_id'"
    end

    return if external_id_attribute.end_with? 'id'

    errors.add :external_id_attribute, "must end in '_id'. Consider using the name '#{name.singularize}_ext_id'"
  end

  def config_uniqueness
    res = self.class.active.where(name: name.downcase).where.not(id:)
    errors.add :name, 'must be unique' if !disabled && !res.empty?
    res = self.class.active.where(external_id_attribute: external_id_attribute.downcase).where.not(id:)
    errors.add :external_id_attribute, 'must be unique' if !disabled && !res.empty?
  end

  def generate_usage_reports
    return unless !disabled && errors.empty?

    r = usage_report('Assigned')
    unless r
      sql = <<~END_SQL
        select id, #{external_id_attribute}, master_id, user_id from #{name} where master_id is not null
      END_SQL

      Report.create! name: usage_report_name('Assigned'),
                     item_type: ReportItemType,
                     report_type: 'regular_report',
                     auto: false,
                     searchable: false,
                     current_admin: admin,
                     position: 100,
                     sql:
    end

    r = usage_report('Search', ReportItemSearchType)
    unless r
      sql = <<~END_SQL
        select * from #{name} where #{external_id_attribute} = :#{external_id_attribute}
      END_SQL

      sa = <<~END_SA
        #{external_id_attribute}:
          number:
            label: ID
            all: true
            multiple: single
      END_SA

      Report.create! name: usage_report_name('Search'),
                     item_type: ReportItemSearchType,
                     report_type: 'search',
                     auto: false,
                     searchable: true,
                     current_admin: admin,
                     position: 100,
                     sql:,
                     search_attrs: sa
    end

    return unless pregenerate_ids?

    r = usage_report('Unassigned')
    return if r

    sql = <<~END_SQL
      select id, #{external_id_attribute} from #{name} where master_id is null
    END_SQL

    Report.create! name: usage_report_name('Unassigned'),
                   item_type: ReportItemType,
                   report_type: 'regular_report',
                   auto: false,
                   searchable: false,
                   current_admin: admin,
                   position: 100,
                   sql:
  end
end
