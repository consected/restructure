# frozen_string_literal: true

class Admin
  class AppType < Admin::AdminBase
    self.table_name = 'app_types'
    include AdminHandler
    include SelectorCache
    include AppTypeExport

    has_many :user_access_controls, -> { order id: :asc }, autosave: true, class_name: 'Admin::UserAccessControl'
    has_many :app_configurations, -> { order id: :asc }, autosave: true, class_name: 'Admin::AppConfiguration'
    has_many :page_layouts, -> { order id: :asc }, autosave: true, class_name: 'Admin::PageLayout'
    has_many :user_roles, -> { order id: :asc }, autosave: true, class_name: 'Admin::UserRole'
    has_many :role_descriptions, -> { order id: :asc }, autosave: true, class_name: 'Admin::RoleDescription'
    has_many :nfs_store_filters, -> { order id: :asc }, autosave: true, class_name: 'NfsStore::Filter::Filter'
    has_many :protocols, -> { order id: :asc }, autosave: true, class_name: 'Classification::Protocol'

    validates :name, presence: true
    validate :name_not_already_taken
    validates :label, presence: true

    after_save :reset_active_app_types!
    after_create :add_template_access
    after_create :setup_migrations
    after_create :add_admin_user_access

    attr_accessor :associated_external_identifier_names,
                  :associated_activity_log_names,
                  :associated_dynamic_model_names
    attr_reader :skipped_message_template_definition_count

    def name_not_already_taken
      return true if disabled

      !already_taken(:name)
    end

    def to_s
      name
    end

    #
    # Has the active_app_types list of definitions changed since it was last queried?
    def self.active_app_types_changed?
      olat = Settings::OnlyLoadAppTypes
      res = @old_olat != olat
      Rails.logger.warn "active_app_types_changed since last query: #{@old_olat} => #{olat}" if res
      res
    end

    #
    # The app types that are active and loaded on this server.
    # When Settings::OnlyLoadAppTypes (FPHS_LOAD_APP_TYPES) is set, this restricts
    # the result to just those app type ids, in addition to being active
    # (disabled is null or false). When unset, all active app types are returned.
    # Results are memoized per distinct Settings::OnlyLoadAppTypes value until
    # reset_active_app_types! is called (e.g. after an app type is saved) or force
    # is passed.
    # @param force [Boolean] when true, bypass the memoized cache and reload
    # @return [ActiveRecord::Relation<Admin::AppType>]
    def self.active_app_types(force: nil)
      olat = Settings::OnlyLoadAppTypes
      return @active_app_types if @old_olat == olat && @active_app_types && !force

      @old_olat = olat
      @active_app_types = if olat
                            Admin::AppType.active.where(id: olat).order(:id).reload
                          else
                            active.order(:id).reload
                          end
    end

    def self.all_ids_available_to(user)
      return unless user

      # The key must change whenever access controls, roles or app type definitions change,
      # since the result depends on them. Whole-cache clears on those saves currently mask
      # an under-scoped key, but must not be relied upon (see issues #1270 / #1287)
      ckey = "all_app_type_ids_available_to--#{user.id}-#{Admin::UserAccessControl.access_control_version_token}"
      Rails.cache.fetch(ckey) do
        all_available_to(user).map(&:id)
      end
    end

    def self.all_available_to(user)
      return unless user

      atavail = []
      olat = Settings::OnlyLoadAppTypes

      use_ats = active
      use_ats = use_ats.where(id: olat) if olat.present?

      use_ats.each do |a|
        hat = user.has_access_to?(:access, :general, :app_type, alt_app_type_id: a.id)
        atavail << hat.app_type if hat && (!olat || hat.app_type_id.in?(olat))
      end
      atavail.compact
    end

    def self.all_by_name
      res = {}

      active.each do |a|
        res[a.id.to_s] = a.name.underscore
      end

      res
    end

    def self.user_from_email(user_email)
      user = nil
      if user_email
        user = User.active.where(email: user_email).first
        user ||= :unknown
      end

      user
    end

    #
    # Find an active app type by literal ID or name.
    # @param name_or_id [Integer, String] app type id or name
    # @param only_active_on_server [Boolean] when true, restrict the lookup to app types
    #   actually active on this server (respecting Settings::OnlyLoadAppTypes), rather than
    #   all active app types across the whole database
    # @return [Admin::AppType, nil]
    def self.find_active_by_name_or_id(name_or_id, only_active_on_server: false)
      return if name_or_id.to_s.blank?

      scope = only_active_on_server ? active_app_types : active

      if name_or_id.is_a?(Integer) || name_or_id.to_i.to_s == name_or_id
        scope.find(name_or_id)
      else
        scope.find_by_name(name_or_id)
      end
    end

    def active_on_server?
      self.class.active_app_types.include?(self) &&
        Admin::MigrationGenerator.current_search_paths.include?(default_schema_name)
    end

    def valid_user_access_controls
      @valid_user_access_controls ||= user_access_controls.valid_resources.reorder('').order(id: :asc)
    end

    # Select any tables that have some kind of access
    def associated_table_names
      @associated_table_names ||= user_access_controls
                                  .valid_resources([:table]).where(resource_type: :table)
                                  .select(&:access)
                                  .map(&:resource_name)
                                  .uniq
    end

    def valid_associated_activity_logs
      associated_activity_logs valid_resources_only: true
    end

    def memoize_associated_items(type, ckey, force_update: nil, &block)
      memo = self.class.memo_associated_items(type)
      memokey = "associated_items--#{id}--#{type}--#{ckey}"
      return memo[memokey] if memo.key?(memokey) && !force_update

      memo[memokey] = block.call
    end

    def self.memo_associated_items(type)
      @memo_associated_items ||= {}
      @memo_associated_items[type] ||= {}
    end

    def self.reset_memo_associated_items!
      @memo_associated_items = {}
    end

    def reset_associated_item_memos!
      @associated_reports = nil
      @associated_message_templates = nil
      @associated_config_libraries = nil
      @skipped_message_template_definition_count = 0
    end

    # Select activity logs that have some kind of access, typically scoped to a specific app type
    # @return [ActiveRecord::Relation]
    def associated_activity_logs(valid_resources_only: false, not_resource_names: nil, force_update: nil)
      memoize_associated_items(:activity_logs, [valid_resources_only, not_resource_names], force_update:) do
        nrn = not_resource_names

        uacs = if valid_resources_only
                 user_access_controls.valid_resources([:table])
               else
                 user_access_controls.active
               end

        get_names =
          uacs.where(resource_type: :table)
              .select { |a| a.access && a.resource_name.start_with?('activity_log__') && (nrn.nil? || !a.resource_name.in?(nrn)) }
        names = get_names.map { |n| n.resource_name.singularize.sub('activity_log__', '') }.uniq
        names += get_names.map { |n| n.resource_name.sub('activity_log__', '') }.uniq
        self.associated_activity_log_names = names

        sql = <<~END_SQL
          (rec_type is NULL OR rec_type = '') AND (process_name IS NULL OR process_name = '') AND item_type in (?)
          OR (process_name IS NULL OR process_name = '') AND (item_type || '_' || rec_type) in (?)
          OR (rec_type IS NULL OR rec_type = '') AND (item_type || '_' || process_name) in (?)
        END_SQL
        ActivityLog.active.where(sql, names, names, names).reorder('').order(id: :asc)
      end
    end

    def associated_dynamic_models(valid_resources_only: true, not_resource_names: nil, force_update: nil)
      memoize_associated_items(:dynamic_models, [valid_resources_only, not_resource_names], force_update:) do
        nrn = not_resource_names

        uacs = if valid_resources_only
                 user_access_controls.valid_resources([:table])
               else
                 user_access_controls.active
               end

        self.associated_dynamic_model_names =
          uacs.where(resource_type: :table)
              .select { |a| a.access && a.resource_name.start_with?('dynamic_model__') && (nrn.nil? || !a.resource_name.in?(nrn)) }
              .map { |n| n.resource_name.sub('dynamic_model__', '') }
              .uniq

        DynamicModel.active.where(table_name: associated_dynamic_model_names).reorder('').order(id: :asc)
      end
    end

    #
    # Get external identifiers that are active and associated with this app type
    # though user access controls being assigned to them
    # @return [ActiveRecord::Relation] external identifiers returned
    def associated_external_identifiers(_valid_resources_only: true, not_resource_names: nil, force_update: nil)
      memoize_associated_items(:external_identifiers, [_valid_resources_only, not_resource_names],
                               force_update:) do
        nrn = not_resource_names
        eids = ExternalIdentifier.active.pluck(:name)

        self.associated_external_identifier_names =
          user_access_controls
          .valid_resources([:table])
          .where(resource_type: :table)
          .select { |a| a.access && a.resource_name.in?(eids) && (nrn.nil? || !a.resource_name.in?(nrn)) }
          .map(&:resource_name)
          .uniq

        ExternalIdentifier.active.where(name: associated_external_identifier_names).reorder('').order(id: :asc)
      end
    end

    def associated_reports(force_update: nil)
      @associated_reports = nil if force_update
      @associated_reports ||= begin
        names = user_access_controls
                .valid_resources([:report]).where(resource_type: :report)
                .where("access IS NOT NULL and access <> ''")
                .map(&:resource_name)
                .uniq
        names = Report.active.map(&:alt_resource_name).uniq if names.include? '_all_reports_'

        Report.active.where("(REGEXP_REPLACE(item_type, '( |-)', '_', 'g') || '__' || short_name) in (?)",
                            names).reorder('').order(id: :asc)
      end
    end

    def associated_general_selections
      rset =
        associated_table_names.map do |tn|
          "#{tn.singularize}_|#{tn}_"
        end

      rall = "^(#{rset.join('|')})"
      Classification::GeneralSelection.active.where('item_type ~ ?', rall).order(id: :asc)
    end

    def associated_protocols
      t = Classification::Protocol
      t.active.where(app_type: self).or(t.where(app_type: nil)).reorder('').order(id: :asc)
    end

    def associated_sub_processes
      protocol_ids = associated_protocols.pluck(:id)
      Classification::SubProcess.active.where(protocol_id: protocol_ids).reorder('').order(id: :asc)
    end

    def associated_protocol_events
      sub_processes = associated_sub_processes.pluck(:id)
      Classification::ProtocolEvent.active.where(sub_process_id: sub_processes).reorder('').order(id: :asc)
    end

    def associated_item_flag_names
      tns = associated_table_names
      sing_and_plur_tns = tns + tns.map(&:singularize)

      Classification::ItemFlagName
        .active
        .where(item_type: sing_and_plur_tns)
        .reorder('')
        .order(id: :asc)
    end

    def associated_message_templates(force_update: nil)
      @associated_message_templates = nil if force_update
      @associated_message_templates ||= begin
        ms = []
        @skipped_message_template_definition_count = 0
        active_mts = Admin::MessageTemplate.active.to_a

        # Index active_mts once instead of linearly scanning it for every dialog_before/
        # save_trigger entry across every associated activity log and dynamic model - was
        # O(configs * templates), now O(configs + templates).
        by_name_type_template = {}
        by_name_template = {}
        active_mts.each do |b|
          by_name_type_template[[b.name, b.message_type, b.template_type]] ||= b
          by_name_template[[b.name, b.template_type]] ||= b
        end

        associated_activity_logs.all.each do |a|
          next if skip_ungenerated_message_template_definition?(a)

          a.class.cached_definition_for(a).option_configs.each do |c|
            c.dialog_before.each_value do |v|
              res = by_name_type_template[[v[:name], 'dialog', 'content']]
              ms << res if res
            end
            c.save_trigger.each_value do |sts|
              sts = [sts] unless sts.is_a? Array
              sts.each do |stconfig|
                stsconfigs = stconfig.dig(:each, :do) || stconfig
                stsconfigs = [stsconfigs] unless stsconfigs.is_a? Array

                stsconfigs.each do |st|
                  ns = st[:notify] || []
                  ns = [ns] if ns.is_a? Hash

                  ns.each do |v|
                    lt = v[:layout_template]
                    ct = v[:content_template]
                    mt = v[:type]

                    res = by_name_type_template[[lt, mt, 'layout']]
                    ms << res if res
                    res = by_name_type_template[[ct, mt, 'content']]
                    ms << res if res
                  end
                end
              end
            end
          end
        end
        associated_dynamic_models.all.each do |a|
          next if skip_ungenerated_message_template_definition?(a)

          a.class.cached_definition_for(a).option_configs.each do |c|
            c.dialog_before.each_value do |v|
              res = by_name_type_template[[v[:name], 'dialog', 'content']]
              ms << res if res
            end
          end
        end

        associated_reports.all.each do |a|
          rex = Regexp.new('{{template\\\\_block\\\\_(.+?)}}')
          a.description&.scan(rex) do |t|
            res = by_name_template[[t[0]&.gsub('\\_', ' '), 'content']]
            ms << res if res
          end
        end

        ms +=
          active_mts.select do |a|
            a.name.in?(["ui page css - #{name}",
                        "ui page js - #{name}"]) &&
              a.message_type == 'plain' &&
              a.template_type == 'content'
          end.compact

        ms.compact!
        ms.sort { |a, b| a.id <=> b.id }.uniq
      end
    end

    # Which configurations are associated with this app indirectly,
    # by being referenced as a user access control in the app.
    # If there is no user access control, no user can access the
    # model / table, so we assume it is not used.
    # This assumption is reinforced, since new items within an app
    # create a user access control associated with a special user
    # template@template that ensures that we can export configurations
    # that are not directly used, or for which there are no other
    # matching user records on the destination server
    def associated_config_libraries(force_update: nil)
      @associated_config_libraries = nil if force_update
      @associated_config_libraries ||= begin
        ms = []

        associated_activity_logs.all.each do |a|
          ms += OptionConfigs::ActivityLogOptions.config_libraries a
        end

        associated_dynamic_models.all.each do |a|
          ms += OptionConfigs::DynamicModelOptions.config_libraries a
        end

        associated_external_identifiers.all.each do |a|
          ms += OptionConfigs::ExternalIdentifierOptions.config_libraries a
        end

        associated_reports.all.each do |a|
          ms += OptionConfigs::ReportOptions.config_libraries a
        end

        ms.sort { |a, b| a.id <=> b.id }.uniq
      end
    end

    def add_template_access
      Admin::UserAccessControl.create!(role_name: Settings::AppTemplateRole, app_type: self,
                                       resource_type: :general, resource_name: :app_type,
                                       access: :read,
                                       user: User.template_user, current_admin:)
    end

    def setup_migrations
      return true unless Settings::AllowDynamicMigrations

      return true if self.class.active.where(default_schema_name:).count > 1

      migration_generator = Admin::MigrationGenerator.new(default_schema_name)
      migration_generator.add_schema unless Admin::MigrationGenerator.schemas_in_db.include?(default_schema_name)
    end

    #
    # Immediately after creating an app type, add an explicit user access control
    # for the  admin's matching user
    def add_admin_user_access
      user = current_admin.matching_user
      return true unless user

      Admin::UserAccessControl.create app_type: self,
                                      access: :read,
                                      resource_type: :general,
                                      resource_name: :app_type,
                                      user:,
                                      current_admin:
    end

    #
    # Check the option configs in those that have them and return a list of any notices
    # @return [Array]
    def check_option_configs
      res = []
      valid_associated_activity_logs.each do |object_instance|
        ces = OptionConfigs::ExtraOptions.all_option_configs_notices(object_instance)
        res += ces if ces
      end

      associated_dynamic_models.each do |object_instance|
        ces = OptionConfigs::ExtraOptions.all_option_configs_notices(object_instance)
        res += ces if ces
      end

      associated_external_identifiers.each do |object_instance|
        ces = OptionConfigs::ExtraOptions.all_option_configs_notices(object_instance)
        res += ces if ces
      end

      associated_reports.each do |object_instance|
        ces = OptionConfigs::ExtraOptions.all_option_configs_notices(object_instance)
        res += ces if ces
      end

      page_layouts.active.each do |object_instance|
        ces = OptionConfigs::ExtraOptions.all_option_configs_notices(object_instance)
        res += ces if ces
      end

      res
    end

    def self.reset_active_app_types!
      @active_app_types = nil
    end

    private

    def reset_active_app_types!
      self.class.reset_active_app_types!
    end

    def skip_ungenerated_message_template_definition?(definition)
      return false unless @generated_definitions_only
      return false if definition.class.definition_cache.key?(definition.id)

      @skipped_message_template_definition_count += 1
      true
    end
  end
end
