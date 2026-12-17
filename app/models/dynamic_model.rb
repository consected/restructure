# frozen_string_literal: true

class DynamicModel < ActiveRecord::Base
  include Dynamic::VersionHandler
  include Dynamic::MigrationHandler
  include Dynamic::DefHandler
  include Dynamic::DefGenerator
  include AdminHandler

  StandardFields = %w[id created_at updated_at contactid user_id master_id].freeze
  ViewHandlersRequiringMasterId = %w[rec_type contact subject].freeze

  default_scope -> { order disabled: :asc, category: :asc, position: :asc, updated_at: :desc }

  validates :table_name, presence: { message: "can't be blank" }
  validate :validate_table_name
  validate :validate_field_names
  validate :foreign_key_type_compatible
  validate :view_handler_master_foreign_key_compatible
  before_save :set_field_list_from_table
  before_save :set_comments_from_table
  before_create :set_keys_from_columns
  before_create :set_field_types_from_columns

  after_save :setup_data_dictionary

  attr_accessor :editable

  def self.implementation_prefix
    'DynamicModel'
  end

  #
  # Dynamic Models may have singular or plural table names, so we must use
  # this definition rather than the general resource name method
  def resource_name
    "dynamic_model__#{table_name}"
  end

  def clear_rails_cache_on_save?
    false
  end

  # Resource name for a single instance of the model
  def resource_item_name
    resource_name.to_s.singularize.to_sym
  end

  #
  # Class that implements options functionality
  def self.options_provider
    OptionConfigs::DynamicModelOptions
  end

  #
  # Short singular name without prefix - the model name for the implementation
  def implementation_model_name
    table_name.singularize
  end

  def item_type_name
    "dynamic_model__#{implementation_model_name}"
  end

  #
  # All fields used by the implementation are either specified in the field list
  # or if empty, the fields are pulled from the underlying table fields, removing
  # standard fields (such as id, created_at...)
  # @param [true|false|nil] ignore_errors - return empty array rather than raising exception
  # @param [true|false|nil] only_real - only return real table columns, not placeholders, etc
  # @return [Array{String}]
  def all_implementation_fields(ignore_errors: true, only_real: false)
    fl = field_list_array

    res = fl || []
    res.uniq

    if res.empty? && model_class
      begin
        res = model_class.attribute_names - StandardFields
      rescue StandardError => e
        warn "Failed to get all_implementation_fields for reason: #{e.inspect} \n#{e.backtrace.join("\n")}"
        raise e unless ignore_errors

        return []
      end
    end

    res = res.reject { |f| f.index(/^embedded_report_|^placeholder_/) } if only_real

    res
  rescue FphsException => e
    raise e unless ignore_errors

    []
  end

  #
  # A simple (and unreliable) mechanism for forcing the orientation
  # that dynamic model blocks appear in within
  # a panel. Page Layouts is the preferred mechanism for handling this.
  def self.orientation(category)
    return :horizontal if category.to_s.include?('history') || category.to_s.include?('-records')

    :vertical
  end

  #
  # Set up an association to this class on the Master if there is a foreign_key_name set
  # If there is no foreign_key_name set, then this is not attached to a master record
  def add_master_association
    return if disabled || foreign_key_name.blank?

    remove_assoc_class('Master', nil, '')

    man = model_association_name
    if foreign_key_through_external_id
      add_master_association_through_external_id
    else
      Master.has_many man, inverse_of: :master,
                           class_name: "DynamicModel::#{model_class_name}",
                           foreign_key: foreign_key_name,
                           primary_key: master_primary_key_name
    end
    # Add a filtered scope method, which allows master associations to remove non-accessible items automatically
    # This is not the default scope, since it calls #calc_if(:showable_if,...) under the covers, and that may
    # reference the associations itself, causing a cascade of calls
    Master.send :define_method, "#{Master::FilteredAssocPrefix}#{man}" do
      send(man).filter_results
    end
  end

  #
  # The column *on the masters table* that this definition's foreign_key_name values are
  # matched against, for a direct master association. This is not the dynamic model's own
  # primary_key_name, which identifies records within its own table (see issue #1399 - the
  # two used to be conflated in a single setting).
  # Only the direct association consults this. The foreign_key_through_external_id route
  # matches on the external identifier's own ID column instead, so it never reaches here -
  # see #add_master_association and #add_master_association_through_external_id.
  # @return [Symbol | nil] nil only when there is no master association at all
  def master_primary_key_name
    return if foreign_key_name.blank?
    return foreign_key_name.to_sym if master_crosswalk_association?

    :id
  end

  #
  # True when the foreign key matches a masters crosswalk column directly, rather than
  # master_id or an external identifier value.
  def master_crosswalk_association?
    foreign_key_name.present? && Master.crosswalk_attr?(foreign_key_name) && !foreign_key_through_external_id
  end

  #
  # True when records resolve their master through an association rather than a real
  # master_id column, so UserHandler must derive master_id from the association.
  def virtual_master_id?
    master_crosswalk_association? || foreign_key_through_external_id.present?
  end

  #
  # Handle the special case where we want to join with the master through an external identifier
  # and this is defined in the configuration
  # This defines associations on this dynamic model, the intermediate external identifier model
  # and the master.
  # When this is used, a direct `belongs_to :master` association is not defined in the UserHandler.
  def add_master_association_through_external_id
    external_id_model = Resources::Models.find_by(resource_name: foreign_key_through_external_id)&.model
    unless external_id_model
      raise FphsException,
            "_configurations.external_identifier is not a valid resource: #{foreign_key_through_external_id}"
    end

    external_id_attribute = external_id_model.external_id_attribute
    through_ext_id_assoc = foreign_key_through_external_id.to_s.singularize.to_sym

    # We associate this dynamic model with the external identifier
    # and use the latest external identifier to represent the id to match on
    implementation_class.belongs_to through_ext_id_assoc,
                                    class_name: external_id_model.name,
                                    foreign_key: foreign_key_name,
                                    primary_key: external_id_attribute

    # The master can then be matched through the external identifier association
    # UserHandler supplies the virtual master_id used by shared master handling.
    implementation_class.has_one :master, through: through_ext_id_assoc

    # To get back from the master to this dynamic model, we will go back through the
    # the external identifier. The external identifier needs to have an association on it
    # pointing to one of this dynamic model type, matching on the appropriate fields
    external_id_model.has_one one_of_this_association_name,
                              class_name: implementation_class.name,
                              inverse_of: external_id_model.assoc_inverse,
                              foreign_key: foreign_key_name,
                              primary_key: external_id_attribute

    # The master can find all of this type of dynamic model by finding them through
    # the all the external identifier records associated with the master.
    Master.has_many model_association_name,
                    inverse_of: :master,
                    class_name: "DynamicModel::#{model_class_name}",
                    through: external_id_model.definition.model_association_name
  end

  #
  # Get the :foreign_key_through_external_id value from the configurations
  def foreign_key_through_external_id
    @memo_foreign_key_through_external_id ||= {}
    return @memo_foreign_key_through_external_id[:config] if @memo_foreign_key_through_external_id.key?(:config)

    option_configs
    @memo_foreign_key_through_external_id[:config] = configurations&.dig(:foreign_key_through_external_id)&.to_sym
  end

  #
  # Default array of category names, with blanks set to 'default'
  def self.categories
    active.select(:category)
          .distinct(:category)
          .unscope(:order)
          .reload
          .map { |s| s.category || 'default' }
  end

  #
  # Full set of active table names
  def self.table_names
    active.select(:category)
          .distinct(:table_name)
          .unscope(:order)
          .pluck(:table_name)
          .sort
  end

  #
  # Generate the protocol / sub process  / protocol event entries that will be
  # used by implementations when updating and creating records, and subsequently tracking
  # those changes in the tracker history.
  def update_tracker_events
    return unless name && !disabled

    Tracker.add_record_update_entries tracker_name, current_admin, 'record'
    Classification::Protocol.reset_memos
  end

  #
  # Generate the implementation model
  def generate_model
    logger.info "---------------------------------------------------------------------------
************** GENERATING DynamicModel MODEL #{name} ****************
---------------------------------------------------------------------------"

    klass = ::DynamicModel
    failed = false
    @regenerate = nil

    if ready_to_generate? && !failed
      begin
        definition = self
        definition_id = id
        def_table_name = table_name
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
        a_new_class = Class.new(Dynamic::DynamicModelBase) do
          class << self
            attr_accessor :definition_id, :def_table_name

            def definition
              DynamicModel.definition_cache[definition_id]
            end

            # Add method definitions here, since UserHandler relies on it during include
            def no_master_association
              definition.foreign_key_name.blank?
            end

            def foreign_key_name
              @foreign_key_name ||= definition.foreign_key_name.blank? ? nil : definition.foreign_key_name.to_sym
            end

            def primary_key_name
              @primary_key_name ||= definition.primary_key_name.blank? ? :id : definition.primary_key_name.to_sym
            end

            # nil when the definition has no master association at all
            def master_primary_key_name
              definition.master_primary_key_name
            end

            def master_crosswalk_association?
              definition.master_crosswalk_association?
            end

            def virtual_master_id?
              definition.virtual_master_id?
            end

            def foreign_key_through_external_id
              @foreign_key_through_external_id ||= definition.foreign_key_through_external_id
            end

            def external_identifer_assoc
              @external_identifer_assoc ||= definition.external_identifer_assoc
            end
          end

          self.definition_id = definition_id
          # Force the table_name, since it doesn't include external_identifer_ as a prefix, which is the Rails convention for namespaced models
          self.table_name = def_table_name
        end

        a_new_controller = Class.new(DynamicModel::DynamicModelsController) do
          class << self
            attr_accessor :definition
          end

          self.definition = definition
        end

        remove_implementation_class

        res = klass.const_set(model_class_name, a_new_class)
        # Do the include after naming, to ensure the correct names are used during initialization
        res.include UserHandler
        res.include Dynamic::DynamicModelImplementer
        res.include Dynamic::ModelReferenceHandler
        add_handlers(res)

        res.final_setup
        apply_encrypted_attributes(res)

        # Handle extensions with an appropriate name
        ext = Rails.root.join('app', 'models', 'dynamic_model_extension', "#{model_class_name.underscore}.rb")
        if File.exist? ext
          require_dependency ext
          res.include "DynamicModelExtension::#{model_class_name}".constantize
          res.extension_setup if res.respond_to? :extension_setup
        end

        remove_implementation_class Object
        Object.const_set(model_class_name, res)

        # Setup the controller
        remove_implementation_controller_class

        res2 = klass.const_set(full_implementation_controller_name, a_new_controller)
        res2.include DynamicModelControllerHandler
      rescue StandardError => e
        failed = true
        record_generation_failure(e)
        warn "Failure creating dynamic model definition. #{e.inspect}\n#{e.backtrace.join("\n")}"
        logger.info '*************************************************************************************'
        logger.info "Failure creating dynamic log model definition. #{e.inspect}\n#{e.backtrace.join("\n")}"
        logger.info '*************************************************************************************'
      end
    end

    if failed || !ready_to_generate?
      remove_model_from_list
    elsif res
      add_model_to_list res
    end

    @regenerate = res
  end

  #
  # View handlers allow the use of code extensions to implement specific functionality
  # for this model.
  # For example, a view handler 'address' handles country processing and other features
  # of models with specific fields that need address handling
  def add_handlers(res)
    vh = default_options.view_options[:view_handlers]
    return unless vh.present?

    vh.each do |v|
      h = view_handler_def(v)
      # Skip if the ViewHandlers class doesn't exist. We allow UI-only view_handlers to be used
      next unless h

      res.include h
      res.handle_include_extras if res.respond_to? :handle_include_extras
    end
  end

  #
  # Return the ViewHandlers class, if it exists, else return nil
  # @param [String] vh_name
  # @return [Module]
  def view_handler_def(vh_name)
    ViewHandlers.const_get(vh_name.camelize)
  rescue NameError
    nil
  end

  def base_route_segments
    "dynamic_model/#{implementation_model_name.pluralize.to_sym}"
  end

  def base_route_short_name
    implementation_model_name.pluralize.to_sym
  end

  #
  # Load dynamic model routes for all active implementations
  def self.routes_load
    mn = nil
    m = active_model_configurations
    routes = Rails.application.routes
    routes.disable_clear_and_finalize = true
    routes.draw do
      m.each do |dm|
        mn = dm
        pg_name = dm.base_route_segments
        short_pg_name = dm.base_route_short_name
        if dm.foreign_key_name.present?
          next if routes.url_helpers.respond_to?("master_#{pg_name.gsub('/', '_')}_path")

          Rails.logger.info "Setting up routes for dynamic model: #{short_pg_name}"

          resources :masters do
            resources short_pg_name, except: [:destroy], controller: pg_name
            namespace :dynamic_model do
              resources short_pg_name, except: [:destroy]
            end
            get "#{pg_name}/:id/template_config", to: "#{pg_name}#template_config"
          end

          if dm.foreign_key_through_external_id
            namespace :dynamic_model do
              resources short_pg_name, only: %i[show new index]
            end
          end

        else
          next if routes.url_helpers.respond_to?("#{short_pg_name}_path")

          Rails.logger.info "Setting up routes for #{dm}"

          resources short_pg_name, except: [:destroy], controller: pg_name
          namespace :dynamic_model do
            resources short_pg_name, except: [:destroy]
          end
          get "#{pg_name}/:id/template_config", to: "#{pg_name}#template_config"
        end
      end
    end
  rescue StandardError => e
    Rails.logger.error "Failed to set up routes for dynamic model #{mn}: #{e}"
    Rails.logger.error e.short_string_backtrace
  ensure
    routes ||= Rails.application.routes
    routes.disable_clear_and_finalize = false
  end

  # Overrides the shared validate_table_name, adding the digit-after-underscore restriction used for
  # class and resource names. Adds errors rather than returning a result.
  def validate_table_name
    return true if table_name.blank?

    unless dynamic_name_format_valid?(table_name)
      add_dynamic_name_format_error(:table_name, table_name)
      return
    end

    if table_name.index(/_[0-9]/)
      errors.add :name, 'must not contain numbers preceded by an underscore.'
    else
      true
    end
  end

  # Adds errors for invalid names in field_list. When no field_list is set, the names of the fields copied
  # from the table are checked instead, since they become the implementation fields.
  def validate_field_names
    if field_list.blank?
      validate_names(:field_list, default_field_list_array)
    else
      validate_field_name_list(:field_list, field_list)
    end
  end

  def foreign_key_type_compatible
    return if foreign_key_name.blank?

    source_column = dynamic_model_foreign_key_column
    target = foreign_key_type_target
    return unless source_column && target
    return if source_column.type == target[:type]

    errors.add :foreign_key_name,
               "type must match #{target[:name]} (#{source_column.type} versus #{target[:type]})"
  end

  def view_handler_master_foreign_key_compatible
    handlers = begin
      configured_handlers = default_options&.view_options&.[](:view_handlers)
      configured_handlers.is_a?(Array) ? configured_handlers : [configured_handlers]
    rescue StandardError
      []
    end
    required_handlers = handlers.compact.map { |handler| handler.to_s.underscore }
    required_handlers.select! { |handler| ViewHandlersRequiringMasterId.include?(handler) }
    required_handlers.uniq!
    return if required_handlers.empty? || foreign_key_name.to_s == 'master_id'

    errors.add :foreign_key_name,
               "must be master_id for view handler(s): #{required_handlers.join(', ')}"
  end

  def dynamic_model_foreign_key_column
    qualified_table_name = [schema_name, table_name].compact.join('.')
    unless Admin::MigrationGenerator.table_or_view_exists?(qualified_table_name)
      Rails.logger.warn "Dynamic model #{name.inspect} (#{self.class.name}##{id || 'new'}) " \
                        "cannot validate foreign key #{foreign_key_name.inspect}: " \
                        "table or view #{qualified_table_name.inspect} does not exist"
      return
    end

    Admin::MigrationGenerator.connection.columns(qualified_table_name)
                             .find { |column| column.name == foreign_key_name.to_s }
  rescue ActiveRecord::StatementInvalid
    nil
  end

  def foreign_key_type_target
    if Master.crosswalk_attr?(foreign_key_name)
      column = Master.columns_hash[foreign_key_name.to_s]
      { name: "Master.#{foreign_key_name}", type: column.type } if column
    elsif foreign_key_through_external_id
      external_id_model = Resources::Models.find_by(resource_name: foreign_key_through_external_id)&.model
      return unless external_id_model

      attribute = external_id_model.external_id_attribute.to_s
      column = external_id_model.columns_hash[attribute]
      { name: "#{foreign_key_through_external_id}.#{attribute}", type: column.type } if column
    end
  end

  #
  # before_save trigger forces the field list to be set, based on database fields
  # @return [String] - space separated field list
  def set_field_list_from_table(force: nil)
    self.field_list = default_field_list_array.join(' ') if force || field_list.blank?
  end

  def default_field_list_array
    return [] unless Admin::MigrationGenerator.table_or_view_exists? table_name

    tc = Admin::MigrationGenerator.table_column_names(table_name)
    tc - StandardFields
  rescue StandardError => e
    logger.warn "Failed to get the default_field_list_array, probably because the class is not available.\n#{e}"
    []
  end

  #
  # before_save trigger forces the comments configuration to be set, based on
  # database table comment and field comments
  def set_comments_from_table(force: nil)
    return unless Admin::MigrationGenerator.table_or_view_exists? table_name

    # Ensure the new options have reloaded
    option_configs
    # Get the table comments configurations
    tc = table_comments || {}
    return if !force && (tc.key?(:table) || tc.key?(:fields))

    tc = {}
    table_comment = Admin::MigrationGenerator.table_comment(table_name, schema_name)
    # The table had a table comment
    tc[:table] = table_comment if table_comment

    # Refresh the shared cache, since these comments are written back to the database by a later migration
    column_comments = Admin::MigrationGenerator
                      .column_comments(force: true)
                      .select { |c| c['schema_name'] == schema_name && c['table_name'] == table_name }

    tc[:fields] = {}
    # Check each each field for a comment in the database
    field_list_array.each do |fname|
      cc = column_comments.find { |c| c['column_name'] == fname }
      next unless cc && cc['column_comment']

      tc[:fields][fname] = cc['column_comment']
    end

    return unless tc[:table] || tc[:fields].present?

    hash = { '_comments' => tc }
    prepend_to_options(hash)
  end

  #
  # If we are creating a new dynamic model referring to a table that already exists,
  # we can use the existence of certain DB columns to populate the dynamic model config.
  # If the id column doesn't exist for example, perhaps it would make sense to use
  # the actual primary key on the table. From an app perspective, id makes most sense when
  # it exists.
  def set_keys_from_columns
    return unless Admin::MigrationGenerator.table_or_view_exists? table_name

    tc = Admin::MigrationGenerator.table_column_names(table_name)
    self.primary_key_name = 'id' if primary_key_name.blank? && tc.include?('id')
    self.foreign_key_name = 'master_id' if foreign_key_name.blank? && tc.include?('master_id')
  end

  #
  # If we are creating a new dynamic model referring to a table that already exists,
  # setup the options YAML text with DB column types from the database.
  def set_field_types_from_columns(force: nil)
    return unless Admin::MigrationGenerator.table_or_view_exists? table_name

    # Ensure the new options have reloaded
    option_configs
    return if !force && db_columns.present?

    dbc = {}
    table_columns.each do |col|
      dbc[col.name.to_s] = {
        type: col.type.to_s
      }
      dbc[col.name.to_s][:array] = true if col.array?
    end

    return if dbc.empty?

    hash = { '_db_columns' => dbc }
    prepend_to_options(hash)
  end

  #
  # Add the hash to the start of the options text, replacing any existing section
  # with the same key. The existing section boundary is found by scanning lines
  # forward from the key until the first line that starts with a non-whitespace
  # character (the next top-level key, comment, or other column-0 content).
  def prepend_to_options(hash)
    hash.deep_stringify_keys!
    key = hash.keys.first
    new_options = String.yaml_dump(hash)
    self.options ||= ''
    lines = options.lines
    start_idx = lines.index { |l| l.match?(/\A#{Regexp.escape(key)}:/) }

    self.options = if start_idx
                     end_offset = lines[(start_idx + 1)..].find_index do |l|
                       l.match?(/\A\S/)
                     end
                     abs_end_idx = end_offset ? start_idx + 1 + end_offset : lines.length
                     before = lines[0...start_idx].join
                     after = lines[abs_end_idx..].join
                     "#{before}#{new_options}\n\n#{after}"
                   else
                     "#{new_options}\n\n#{options}"
                   end

    self.options = options.gsub(/^---.*\n/, '')
  end

  #
  # Set up the data dictionary if _data_dictionary: {study: , domain:} options have been specified
  # This is run after_save
  def setup_data_dictionary
    return unless data_dictionary && data_dictionary[:study] && data_dictionary[:domain]

    return if data_dictionary[:prevent_update]

    data_dictionary_handler.refresh_variables_records
  end

  #
  # Produce a data dictionary handler
  def data_dictionary_handler
    @data_dictionary_handler ||= Dynamic::DataDictionary.new(self)
  end

  #
  # After a migration, get updates to the configuration
  def update_config_from_table
    set_field_list_from_table force: true
    set_comments_from_table force: true
    set_field_types_from_columns force: true
    option_configs
  end
end
