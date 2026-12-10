# frozen_string_literal: true

module Reports
  module ReportEditing
    extend ActiveSupport::Concern

    included do
      scope :editable_data_reports, -> { where(Arel.sql("edit_model IS NOT NULL AND edit_model <> ''")) }
    end

    class_methods do
      #
      # Editable reports can have general selections attached to them. This method allows that.
      def item_types_cache_version
        [Dynamic::DefinitionCacheVersion.token, count, maximum(:updated_at)&.utc&.iso8601(6)].join('-')
      end

      def item_types(refresh: false)
        Dynamic::DefinitionCache.fetch('Report.item_types', item_types_cache_version, refresh:) do
          res = []
          editable_data_reports.each do |r|
            next if r.selection_fields.blank?

            res += r.selection_fields.split(/[^a-zA-Z0-9_]/).collect do |c|
              "report_#{r.name.id_underscore}_#{c.downcase}".to_sym
            end
          end
          res
        end
      end
    end

    # Can the results be edited?
    def editable_data?
      !edit_model.blank?
    end

    # Can add items to the results?
    def creatable_data?
      editable_data?
    end

    # Whether edits target a model controlled by admin behavior or an admin_id column.
    # @param table_name [String, nil] optional placeholder table override
    # @return [Boolean]
    def edit_model_requires_admin?(table_name: nil)
      model_class = edit_model_class(table_name:)
      return false unless model_class

      (model_class < AdminHandler) ||
        model_class.name.to_s.start_with?('Admin::') ||
        model_class.attribute_names.include?('admin_id')
    end

    # Whether an admin-controlled model supports creation by a user.
    # @param table_name [String, nil] optional placeholder table override
    # @return [Boolean]
    def edit_model_allows_restricted_admin_create?(table_name: nil)
      model_class = edit_model_class(table_name:)
      return false unless model_class && model_class < AdminHandler
      return false unless model_class.admin_optional
      return false if model_class == Admin

      model_class.attribute_names.include?('user_id') &&
        model_class.public_method_defined?(:current_user=)
    end

    def substitute_table_name_and_fields(params)
      if edit_model == '{{table_name}}'
        resolved_table_name = resolved_edit_model_table_name(params[:table_name])
        return unless resolved_table_name

        self.edit_model = resolved_table_name
      end

      emc = edit_model_class
      return unless emc

      flist = emc.attribute_names - ReportsController::NotPermittedParams.map(&:to_s)
      self.edit_field_names = flist.join(',') if edit_field_names == '{{table_fields}}'
    end

    # If the results can be edited, what class represents each result
    # @param table_name [String, nil] resolved table name for a placeholder edit_model
    # @return [Class, nil]
    def edit_model_class(table_name: nil)
      return unless editable_data?

      table_name = if edit_model == '{{table_name}}'
                     resolved_edit_model_table_name(table_name)
                   else
                     resolved_edit_model_table_name(edit_model)
                   end
      return unless table_name

      @edit_model_classes ||= {}
      @edit_model_classes[table_name] ||= resolve_edit_model_class(table_name)
    end

    # Resolve a table to a registered or discoverable ActiveRecord class.
    # Unknown tables receive an anonymous ReportBase class scoped to this report.
    # @param table_name [String] validated table name
    # @return [Class]
    def resolve_edit_model_class(table_name)
      model_class = Resources::Models.find_by(table_name:)&.dig(:model)
      model_class ||= known_model_class_for(table_name)
      model_class ||= ActiveRecord::Base.descendants.find do |candidate|
        !candidate.abstract_class? && !(candidate < ReportBase) && candidate.table_name == table_name
      end

      if model_class
        model_class
      else
        model_class_name = table_name.camelize.classify
        definition = self
        model_class = Class.new(ReportBase) do
          self.table_name = table_name
          self.definition = definition
        end
        model_class.define_singleton_method(:name) { "Report::#{model_class_name}" }
        model_class.define_singleton_method(:to_s) { name }
        model_class
      end
    end

    # Resolve known model classes without depending on eager loading or Resources::Models state.
    # @param table_name [String] validated table name
    # @return [Class, nil]
    def known_model_class_for(table_name)
      namespace_prefixes = {
        nil => [],
        'Admin' => %w[admin],
        'Classification' => %w[classification],
        'Datadic' => %w[datadic],
        'Imports' => %w[imports],
        'Messaging' => %w[messaging],
        'NfsStore::Filter' => %w[nfs_store_filter nfs_store],
        'NfsStore::Manage' => %w[nfs_store_manage nfs_store],
        'Redcap' => %w[redcap],
        'Users' => %w[users user]
      }

      namespace_prefixes.flat_map do |namespace, prefixes|
        class_names = [table_name]
        prefixes.each { |prefix| class_names << table_name.delete_prefix("#{prefix}_") }
        class_names.uniq.map do |candidate_table_name|
          [namespace, candidate_table_name.classify].compact.join('::')
        end
      end.uniq.filter_map(&:safe_constantize).find do |candidate|
        candidate.respond_to?(:table_name) && candidate.table_name == table_name
      end
    end

    # List all configured fields for editing, although not all of these fields may actually be updatable in reality
    def all_configured_edit_fields
      @all_configured_edit_fields ||= edit_field_names.split(/[^a-zA-Z0-9_]/).reject(&:blank?).collect(&:to_sym)
    end

    # Edit fields that can be updated in a record
    def edit_fields
      all_configured_edit_fields - search_reports_fields - [:id]
    end

    # List any search_reports_ fields that represent criteria to feed to another report in the UI
    def search_reports_fields
      @search_reports_fields ||= all_configured_edit_fields.select { |s| s.to_s.start_with?('search_reports_') }
    end

    private

    # Validate and normalize a table name supplied by report editing configuration or params.
    # @param table_name [String, Symbol, nil] candidate table name
    # @return [String, nil]
    def resolved_edit_model_table_name(table_name)
      table_name = table_name.to_s.downcase
      return if table_name.blank? || !table_name.match?(/\A[a-zA-Z_][a-zA-Z0-9_]*\z/)

      table_name
    end
  end
end
