# frozen_string_literal: true

module Dynamic
  module DefGenerator
    extend ActiveSupport::Concern

    included do
      after_save :generate_model, if: -> { ready_to_generate? }
      after_save :check_implementation_class

      after_save :add_master_association, if: -> { @regenerate }
      after_save :add_user_access_controls, if: -> { @regenerate }
      after_save :routes_load, if: -> { @regenerate }
      after_save :reset_active_model_configurations!, if: -> { @regenerate || disabled }
      after_save :handle_config_triggers

      # This double reset is intentional; options-only edits skip regeneration but still leave loaded records stale
      after_commit :reset_active_model_configurations!, if: lambda {
        @regenerate || disabled || saved_change_to_attribute?(self.class.option_configs_attr)
      }

      after_commit :update_tracker_events, if: -> { @regenerate }
      after_commit :clean_schema, if: -> { @regenerate }
      after_commit :rotate_dynamic_definition_cache_version
      after_commit :other_regenerate_actions
      after_commit :handle_disabled, if: -> { disabled }
      after_update_commit :reload_routes_after_definition_change, if: -> { saved_change_to_disabled? }
      after_create_commit :reload_routes_after_definition_change
      attr_accessor :force_regenerate
    end

    class_methods do
      # Messages for definitions whose implementation class failed to generate, keyed by definition id
      def generation_failures
        @generation_failures ||= {}
      end

      #
      # Run through the configurations to implement them and make them available for use
      # Since ActivityLog types actually preload DynamicModel and ExternalIdentifier types
      # typically this is only called as ``::ActivityLog.define_models`
      def define_models
        preload

        begin
          dma = active_model_configurations force_update: true

          logger.info "Generating models #{name} #{dma.length}"

          dma.each do |dm|
            dm.generate_model
            # Force the admin for cases that this is run outside of the admin console
            # It is expected that this is mostly when originally seeding the database
            next if dm.current_admin

            # No current admin is set, so use the last admin to update the record.
            # Ensure the admin is set to enabled, but avoid persisting the change, which would be incorrect.
            # This should be sufficient to allow subsequent calls related to define_models to succeed.
            dm.admin.disabled = false
            dm.current_admin = dm.admin
          end
        rescue Exception => e
          msg = "Failed to generate models. Hopefully this is only during a migration. \n***** #{e.inspect}"
          STDERR.puts msg
          STDERR.puts e.short_string_backtrace
          Rails.logger.warn msg
        end
      end

      # Reload routes when a definition is regenerated
      def routes_reload
        Rails.logger.info 'Reloading routes based on dynamic def generator'
        Rails.application.routes_reloader.reload!
      end

      # Enable active configurations for the dynamic type
      # This checks that underlying tables are available, the implementation
      # class is defined, and then it adds associations to Master
      # Both log and put any errors to stdout, since this may run in a migration
      # and a log alone won't be visible to the end user
      # To ensure that the db migrations can run,
      # check for the existence of the appropriate admin table
      # before attempting to do anything. Otherwise Rake tasks fail and
      # the admin table can't be generated, preventing setup of the app.
      # @param [true|nil] disable_on_failure - default nil - disables definition on failure
      #                                      - Since this is destructive, use is most likely only in test
      def enable_active_configurations(disable_on_failure: nil)
        if Admin::MigrationGenerator.table_or_view_exists? table_name
          active_model_configurations.each do |dm|
            klass = if dm.is_a? ExternalIdentifier
                      Object
                    else
                      dm.class.name.constantize
                    end

            if rtg = dm.ready_to_generate? &&
                     icd = dm.implementation_class_defined?(klass, fail_without_exception: true)
              dm.add_master_association
            else
              msg = "Failed to enable #{dm} #{dm.id} #{dm.resource_name}. Table ready? #{dm.table_or_view_ready?}. Ready to generate? #{rtg}. Class defined? #{icd}. Implementation class defined? #{icd}. #{disable_on_failure && 'Disabling!'}"
              warn msg
              Rails.logger.warn msg
              dm.class.where(id: dm.id).update_all(disabled: true) if disable_on_failure
            end
          end
        else
          msg = "Table doesn't exist yet: #{table_name}"
          warn msg
          Rails.logger.warn msg
        end
      rescue StandardError, Psych::Exception => e
        Rails.logger.error "Error enabling active configurations: #{e.message}"
        Rails.logger.error e.short_string_backtrace
      end

      #
      # Refresh definitions whose persisted timestamps or generated classes are not
      # verified against the shared token, including changes made on another worker.
      def refresh_outdated
        status = definition_refresh_status
        if status == :current
          # The token moved without any change this worker needs, so record it for the query-free fast path
          mark_definition_refresh_current! unless @verified_definition_cache_token == Dynamic::DefinitionCacheVersion.token
          return
        end

        if status == :library_only_changed
          Rails.logger.warn "Refreshing config library dependents for #{name}"
          reset_active_model_configurations!
          active.each do |definition|
            next unless definition.options_text&.include?('# @library ')

            definition.force_option_config_parse(raise_bad_configs: false)
            definition_cache[definition.id] = definition
          end
          mark_definition_refresh_current!
          return
        end

        Rails.logger.warn "Refreshing outdated #{name}"
        reset_active_model_configurations!
        # History rows may have been added by another worker, so drop the process-wide version lists
        clear_all_versions_memo
        defs = active_model_configurations.reorder('').order('updated_at desc nulls last')
        any_new = false
        regenerated_ids = []
        defs.each do |definition|
          resource_name = definition.resource_name
          updated_at = definition.updated_at
          loaded = Resources::Models.find_by(resource_name:)&.model&.definition

          unless definition.table_or_view_ready?
            Rails.logger.warn "refresh_outdated dynamic def #{definition.class.name} table or view is not ready"
            next
          end

          implementation_namespace = definition.is_a?(ExternalIdentifier) ? Object : definition.class.name.constantize
          next if same_definition_version?(loaded, definition) &&
                  definition.implementation_class_defined?(implementation_namespace, fail_without_exception: true)

          Rails.logger.warn "Refreshing #{resource_name}, last updated at #{updated_at}"
          is_new_definition = loaded.nil?
          any_new ||= is_new_definition
          regenerated_ids << definition.id
          regenerate_from_stored(definition, this_is_new: is_new_definition)
        end

        routes_reload if any_new
        mark_definition_refresh_current!(regenerated_ids:)
      end

      # Regenerate the implementation and parsed configuration from a freshly loaded definition record
      def regenerate_from_stored(definition, this_is_new: false)
        definition.force_regenerate = true
        definition.generate_model
        definition.check_implementation_class
        definition.force_option_config_parse
        definition.add_master_association
        # definition.add_user_access_controls
        definition.reset_active_model_configurations! if this_is_new
        # definition.update_tracker_events
        definition.other_regenerate_actions
      end

      # Cache the current definitions that are in use within the appropriate dynamic definition class,
      # so that an implementation can always look up the current definition rapidly
      def definition_cache
        @definition_cache ||= {}
      end

      def reset_active_model_configurations!
        Admin::AppType.reset_memo_associated_items!
        @active_model_configurations = nil
      end

      # End of class_methods
    end

    # Definitions parsed before a referenced class was generated later in the same pass drop that reference
    def self.resolve_cached_forward_references!
      [DynamicModel, ActivityLog, ExternalIdentifier].each do |definition_class|
        definition_class.definition_cache.each_value do |definition|
          next unless definition.option_configs_have_unresolved_references?

          definition.force_option_config_parse(raise_bad_configs: false)
        end
      end
    end

    #
    # Handle reloading of routes on regeneration
    def routes_load
      Admin::AppTypeImport.run_now_or_after_import([:dynamic_definition_routes_load, self.class]) do
        self.class.routes_load
      end
    end

    #
    # Simple test to see if the controller associated with the implementation model is defined
    # @param [Module | Class] parent_class is the parent for the controller, to handle namespacing issues
    # @return [Boolean]
    def implementation_controller_defined?(parent_class = Module)
      return false unless full_implementation_controller_name

      # Check that the class is defined
      klass = parent_class.const_get(full_implementation_controller_name)
      klass.is_a?(Class)
    rescue NameError
      false
    end

    # Is the implementation class for this configuration defined so that it
    # can be instantiated?
    # @param [Module | Class] parent_class
    # @param [Hash] opt options
    # @option opt [String] :class_name is an alternative class name within the
    #   parent class to test. This can be used to avoid namespacing issues
    # @option opt [Boolean] :fail_without_exception if true we return a Boolean rather than raising an exception
    # @option opt [Boolean] :not_found_ok if true, a missing class is expected (for example, when checking
    #   whether an old class exists before generating a new one) and is logged at debug level rather than warn
    # @return [Boolean] true if the class is defined, and false or a raised exception depending on the options
    def implementation_class_defined?(parent_class = Module, opt = {})
      icn = opt[:class_name] || full_implementation_class_name
      return false unless icn

      # Check that the class is defined
      klass = parent_class.const_get(icn)
      res = klass.is_a?(Class)

      return false unless res

      begin
        unless table_or_view_ready?
          raise FphsException, "Won't try to get class #{icn} - table or view not ready #{table_name}"
        end

        # Check if it can be instantiated correctly - if it can't, allow it to raise an exception
        # since this is seriously unexpected
        klass.new(skip_presets: true)
      rescue Exception => e
        err = "Failed to instantiate the class #{icn} in parent #{parent_class}: #{e}"
        logger.warn err
        logger.warn e.short_string_backtrace
        raise FphsException, err unless opt[:fail_without_exception]

        # By default, return false if an error occurred attempting the initialization.
        # In certain cases (for example, checking if a class exists so it can be removed), returning true if the
        # class is defined regardless of whether it can be initialized makes most sense. Provide an option to support this.
        opt[:fail_without_exception_newable_result]
      end
    rescue NameError => e
      err = "Failed to get the class #{icn} in parent #{parent_class}: #{e}"
      if opt[:not_found_ok]
        logger.debug err
      else
        logger.warn err
      end
      false
    end

    #
    # Decide whether to regenerate a model based on it not existing already in the namespace
    # @return [Class | nil] truthy result unless the model exists in the namespace
    def prevent_regenerate_model
      return if force_regenerate || !ready_to_generate?

      got_class = begin
        full_implementation_class_name.constantize
      rescue StandardError
        nil
      end
      return unless got_class&.to_s&.start_with?(self.class.implementation_prefix)

      return unless fields_match_columns?

      table_changed = got_class.table_name != table_name
      if table_changed
        msg = "Table name changed in definition #{self}: " \
              "current #{got_class.table_name} != #{table_name}"
        Rails.logger.warn msg
        puts msg if Rails.env.test?
        return
      end

      got_class
    end

    #
    # Check the defined field list matches the columns in the database. If not,
    # we may need to regenerate the model
    def fields_match_columns?
      fields = all_implementation_fields(only_real: true)
      # fields.reject! { |f| f.index(/^embedded_report_|^placeholder_/) }

      (fields.sort - table_columns.map { |c| c.name.to_s }.sort).empty?
    end

    # Is the definition ready for a class to be defined?
    # Is it enabled and does it have an underlying table?
    def ready_to_generate?
      !disabled && table_or_view_ready?
    end

    #
    # Check if the underlying database table exists
    # @return [boolean]
    def table_or_view_ready?
      Admin::MigrationGenerator.table_or_view_exists?(table_name)
    rescue StandardError => e
      @extra_error = e
      false
    end

    # Tracker events are required for each dynamic class. It is the
    # responsibility of the individual definition classes to handle this
    def update_tracker_events
      raise 'DynamicModel configuration implementation must define update_tracker_events'
    end

    # After a regeneration, certain other cleanups may be required
    def other_regenerate_actions
      return if disabled

      Admin::AppTypeImport.run_now_or_after_import([:dynamic_definition_preload, self.class]) do
        self.class.preload
      end
      Rails.logger.info 'Reloading column definitions'
      implementation_class.reset_column_information

      if respond_to?(:item_type_name) && ItemFlag.active_class_names.include?(item_type_name.ns_underscore)
        ItemFlag.add_master_association(item_type_name.ns_underscore)
      end

      Rails.logger.info 'Refreshing item types'
      Admin::AppTypeImport.run_now_or_after_import(:general_selection_item_types_refresh) do
        Dynamic::DefinitionCache.with_refresh_suppressed do
          Classification::GeneralSelection.item_types refresh: true
        end
      end
    end

    def reload_routes_after_definition_change
      Admin::AppTypeImport.run_now_or_after_import(:dynamic_definition_routes_reload) do
        self.class.routes_reload
      end
    end

    # After disabling an item, clean up any mess
    def handle_disabled
      Rails.logger.info 'Refreshing item types'
      begin
        Classification::GeneralSelection.item_types refresh: true
      rescue NameError
        Rails.logger.info "Failed to clear general selections for #{model_class_name}"
      end

      remove_model_from_list
      remove_assoc_class 'Master'
      remove_implementation_class
      remove_implementation_controller_class
    end

    #
    # Apply Rails `encrypts` declarations to the implementation class for any fields
    # marked with `encrypted: true` in the _db_columns configuration.
    # This enables transparent encryption/decryption of field values using
    # ActiveRecord::Encryption.
    # @param [Class] impl_class - the generated implementation class
    def apply_encrypted_attributes(impl_class)
      return if db_columns.blank?

      # db_columns values may be plain Hashes (legacy) or NamedConfiguration
      # objects (post-BaseConfiguration refactor). Both respond to [].
      encrypted_fields = db_columns.select do |_field, config|
        next false if config.nil?
        next config[:encrypted] if config.respond_to?(:[])

        false
      end
      return if encrypted_fields.empty?

      encrypted_fields.each do |field_name, config|
        provider = build_digest_key_provider(config[:hash_digest_class])
        impl_class.encrypts field_name, key_provider: provider
        Rails.logger.info "Applied encryption to field #{field_name} on #{impl_class.name}"
      end
    end

    # Build a DerivedSecretKeyProvider using the specified digest class.
    # Falls back to SHA256 for a blank or unsupported value - config validation
    # (DbColumns#validate_hash_digest_class_values) is advisory only and does not
    # block save, so this must independently enforce the same allowlist to avoid
    # silently deriving a weaker (or non-existent) digest.
    # @param digest_class_name [String, Symbol, nil] 'sha1' or 'sha256' (defaults to 'sha256')
    # @return [ActiveRecord::Encryption::DerivedSecretKeyProvider]
    def build_digest_key_provider(digest_class_name)
      allowed = OptionConfigs::ExtraOptionConfigs::DbColumns::ALLOWED_HASH_DIGEST_CLASSES
      requested = digest_class_name.presence&.to_s&.downcase
      resolved = allowed.include?(requested) ? requested : 'sha256'
      digest_class = OpenSSL::Digest.const_get(resolved.upcase)
      key_generator = ActiveRecord::Encryption::KeyGenerator.new(hash_digest_class: digest_class)
      ActiveRecord::Encryption::DerivedSecretKeyProvider.new(
        ActiveRecord::Encryption.config.primary_key,
        key_generator: key_generator
      )
    end

    # A list of model names and definitions is stored in the class so we can
    # quickly see what dynamic classes are available elsewhere
    # Add an item to this list
    def add_model_to_list(m)
      tn = implementation_model_name
      self.class.generation_failures.delete(id)
      self.class.models[tn] = m
      logger.info "Added new model #{tn}"
      self.class.model_names << tn unless self.class.model_names.include? tn
      Resources::Models.add(m)
    end

    # Remember why this definition's class could not be generated, until it next generates successfully
    # @param [Exception | String] error
    def record_generation_failure(error)
      self.class.generation_failures[id] = error.to_s
    end

    # Remove an item from the list of available dynamic classes
    # @param [String] tn (optional)
    def remove_model_from_list(tn = nil)
      tn ||= implementation_model_name
      logger.info "Removed disabled model #{tn}"
      self.class.models.delete(tn)
      self.class.model_names.delete(tn)
      Resources::Models.remove(resource_name:)
    end

    # Dump the old association
    def remove_assoc_class(in_class_name, alt_target_class = nil, short_class_name = nil)
      cns = in_class_name.to_s.split('::')
      klass = if cns.first == 'DynamicModel'
                cns[0..1].join('::').constantize
              else
                cns.first.constantize
              end

      short_class_name = cns.last unless alt_target_class || short_class_name
      alt_target_class ||= model_class_name.pluralize
      alt_target_class = alt_target_class.gsub('::', '')
      assoc_ext_name = "#{short_class_name}#{alt_target_class}AssociationExtension"
      return unless klass.const_defined?(assoc_ext_name.to_sym)

      # The class may not exist yet (for example, on first generation), which is expected here
      remove_const_for(klass, assoc_ext_name) if implementation_class_defined?(Object, not_found_ok: true)
    rescue StandardError => e
      logger.debug "Failed to remove #{assoc_ext_name} : #{e}"
    end

    def remove_implementation_class(alt_prefix_class = nil)
      klass = alt_prefix_class || prefix_class
      # This may fail if an underlying dependent class (parent class) has been redefined by
      # another dynamic implementation, such as external identifier.
      # A missing class is also expected here on first generation, since there is nothing to remove yet
      # Check the exact constant being removed; implementation_class_defined? instantiates the model.
      return unless klass.const_defined?(model_class_name, false)

      remove_const_for(klass, model_class_name)
    rescue StandardError => e
      logger.info <<~END_TEXT
        *************************************************************************************
        Failed to remove the old definition of #{model_class_name}. #{e.inspect}
        *************************************************************************************
      END_TEXT
    end

    def remove_implementation_controller_class
      klass = prefix_class
      return unless implementation_controller_defined?(klass)

      # This may fail if an underlying dependent class (parent class) has been redefined by
      # another dynamic implementation, such as external identifier
      remove_const_for(klass, full_implementation_controller_name)
    rescue StandardError => e
      logger.info <<~END_TEXT
        *************************************************************************************
        Failed to remove the old definition of #{full_implementation_controller_name}. #{e.inspect}
        *************************************************************************************
      END_TEXT
    end

    def remove_const_for(klass, constant_name)
      raise 'Bad attempt to remove a constant' if constant_name.in?(%w[User Admin UsersController AdminsController])

      klass.send(:remove_const, constant_name)
    end

    #
    # Create a user access control for the item with a template role, to
    # ensure that it is correctly exported from an app type, even
    # if no real end users or roles have been applied to it
    # The underlying call will update an existing user access control if it
    # already exists.
    # This is called by an after_save trigger, and may also be used in specs directly
    # when the force named argument is typically used
    # @param [boolean] force the action to happen even
    #    if the item is not ready or is disabled
    # @param [Admin::AppType] app_type to add the user access control to
    # @return [Admin::UserAccessControl] the created or updated user access control
    def add_user_access_controls(force: false, app_type: nil)
      return unless !persisted? || saved_change_to_disabled? || changed_def_name? || force

      begin
        if ready_to_generate? || disabled? || force
          app_type ||= admin.matching_user_app_type
          Admin::UserAccessControl.create_template_control admin,
                                                           app_type,
                                                           :table,
                                                           model_association_name,
                                                           disabled:
        end
      rescue StandardError => e
        raise FphsException,
              "A failure occurred creating user access control for app with: #{model_association_name}.\n#{e}"
      end
    end

    def handle_config_triggers
      # doit = !persisted? || saved_change_to_disabled? || changed_def_name?
      # return unless doit

      Dynamic::DefConfigTriggers.process(self)
    end

    def foreign_key_field_name
      "#{table_name.singularize}_id"
    end

    #
    # Has the model had its name changed in the latest saved definition?
    # @return [true|false]
    def changed_def_name?
      if respond_to? :table_name
        saved_change_to_table_name?
      elsif respond_to? :name
        saved_change_to_name?
      end
    end

    #
    # Get the field_list (or an alternative attribute string) as a
    # cleaned up array of strings
    # The string is a space or comma separated list
    # @param [String] for_attrib string from an alternative attribute
    # @return [Array{String}] strings representing the list of fields
    def field_list_array(for_attrib: nil)
      for_attrib ||= field_list
      for_attrib.split(/[,\s]+/).map(&:strip).reject(&:empty?) if for_attrib
    end

    #
    # Return a selection prefix at the start of `val` when followed by a non-letter.
    # @param [String, Symbol, nil] val candidate field or external identifier name
    # @return [String, nil] matching selection prefix, or nil if none matches
    def reserved_selection_type_prefix(val)
      val.to_s[CalcActions::Common::SelectionTypePattern]
    end

    #
    # Return non-blocking configuration notices for dynamic definitions whose fields
    # start with a reserved condition selection prefix.
    # @param [Array<Symbol>] levels notice severity levels requested (for example `[:errors]`)
    # @return [Array<Hash>] configuration notices
    def additional_configuration_notices(levels:)
      return [] unless levels.include?(:errors)

      reserved_selection_type_notices
    end

    #
    # Build non-blocking configuration notices for reserved-prefix field names
    # configured on this dynamic definition.
    # @return [Array<Hash>] configuration notices
    def reserved_selection_type_notices
      fields = Array(all_implementation_fields(only_real: true)).map(&:to_s).reject(&:blank?).uniq

      fields.filter_map do |field_name|
        prefix = reserved_selection_type_prefix(field_name)
        next unless prefix

        OptionConfigs::ConfigErrors.configuration_notice(
          config_obj: self,
          type: :reserved_selection_type_field_name,
          name: field_name,
          resource_name: respond_to?(:resource_name) ? resource_name : nil,
          config_def: { 'field' => field_name },
          message: "Field name \"#{field_name}\" starts with reserved condition selection prefix \"#{prefix}\". " \
                   'It will be interpreted as a condition selection type rather than a field.',
          extra_details: {
            field_name:,
            reserved_prefix: prefix,
            semantic_validation: true
          }
        )
      end
    end

    #
    # Database table column definitions
    def table_columns
      ActiveRecord::Base.connection.columns(table_name)
    end

    #
    # Check if the implementation class has been correctly defined
    # This checks that the underlying database table has been created.
    # If the table is not available, (and we are in the development environment)
    # a migration for the appropriate schema will be written (and run)
    def check_implementation_class
      return unless !disabled && errors.empty?

      # Check the implementation class is actually defined and can be instantiated
      begin
        res = implementation_class_defined?
      rescue StandardError => e
        err = "Failed to instantiate the class #{full_implementation_class_name}: #{e}"
        logger.warn err
        logger.warn e.short_string_backtrace
        errors.add :name, err
        # Force exit of callbacks
        raise FphsException, err
      end

      # For some reason the underlying table exists but the class doesn't. Inform the admin
      return if res

      err = "The implementation of #{self.class.name}::#{model_class_name} was not completed. " \
            "The DB table #{table_name} has #{'NOT ' unless table_or_view_ready?}been created"
      logger.warn err
      errors.add :name, err
      # Force exit of callbacks
      raise FphsException, err
    end

    #
    # Active model configurations are memoized in a class attribute and need to be reset on a change
    def reset_active_model_configurations!
      self.class.reset_active_model_configurations!
    end

    # If we have forced a regeneration of classes, for example if a new DB table
    # has been created, don't restart the server, just clear the schema cache
    # This is called from an after_commit trigger
    def clean_schema
      # AppControl.restart_server # if Rails.env.production?
      ActiveRecord::Base.connection.schema_cache.clear!
    end

    def rotate_dynamic_definition_cache_version
      Dynamic::DefinitionCacheVersion.rotate!
    end

    # Another worker may have saved this definition since this worker parsed its config. Rather than wait
    # for #refresh_outdated (which tolerates small timestamp differences), compare against the stored
    # row and regenerate from it, so a token read from the DB always corresponds to the config in use.
    # @return [ActiveRecord::Base] the definition this worker now uses for the record
    def reload_if_stale
      stored = self.class.active_model_configurations.reorder('').find_by(id:)
      return self if stored.nil? || self.class.same_definition_version?(self, stored)
      return self unless stored.table_or_view_ready?

      Rails.logger.warn "Reloading #{self.class.name} #{resource_name}, stored update differs from loaded"
      self.class.clear_all_versions_memo
      self.class.regenerate_from_stored(stored)
      self.class.definition_cache[id] || stored
    end

    # Get a complete set of all tables to be accessed by embed configurations
    def all_direct_embed_tables
      option_configs.map(&:embed).compact.map do |oc|
        oc.dup
      end
    end

    # Get a complete set of all tables to be accessed by model reference configurations,
    # with a value representing what they are associated from.
    def all_referenced_tables
      res = []

      option_configs.map(&:references).compact.each do |act_refs|
        res += referenced_table_def(act_refs)
      end

      res
    rescue StandardError => e
      raise FphsException, <<~END_TEXT
        Failed to use the extra log options. It is likely that the 'references:' attribute of one of
        activities is not formatted as expected, or a @library inclusion has an error. #{e}
      END_TEXT
    end

    def referenced_table_def(act_refs)
      res = []
      act_refs.each do |ref_name, outer_config|
        outer_config.each do |full_name, ref_config|
          details = ref_config.slice(:to_table_name, :to_schema_name, :to_model_class_name, :to_class_type,
                                     :from, :without_reference, :no_master_association, :label)
          details.merge! reference_name: ref_name, full_ref_name: full_name
          res << details
        end
      end
      res
    end
  end
end
