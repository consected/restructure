# frozen_string_literal: true

module ReportsHelper
  def editable?
    return if @embedded_report

    @editable = @report.editable_data? && report_edit_model &&
                (report_admin_can_edit? || report_user_can_edit?)
  end

  def creatable?
    return if @embedded_report

    @creatable = @report.creatable_data? && report_edit_model &&
                 (report_admin_can_create? || report_user_can_create?) &&
                 !@view_options&.prevent_adding_items
  end

  def report_edit_btn(id)
    return unless id

    rp = edit_report_path(id, report_id: @report.id, filter: filter_params_permitted, table_name: params[:table_name],
                              runner_hash: @report.runner.runner_hash)
    link_to '',
            rp,
            remote: true,
            class: 'edit-entity glyphicon glyphicon-pencil'
  end

  #
  # Get the id field value for the current report result row
  # Will attempt to use the id field from the report runner. If this is not
  # set (which is unlikely), it will use the first field in the results.
  # If the runner specifies a field name, but it is not in the results,
  # then we raise an exception.
  # @param [Array] list_item
  # @return [Objec] the result value
  def id_field_value(list_item)
    # Find the column number for the id field, if not already set
    # Returns 0 if the runner doesn't return an id field, which is unlikely
    @col_num ||= if @runner&.data_reference&.id_field
                   fn = @runner.data_reference.id_field
                   @results.fields.index(fn)
                 else
                   0
                 end
    raise FphsException, "No id field #{fn} in results" unless @col_num

    list_item[@col_num]
  end

  def report_edit_cancel
    link_to '',
            '#',
            id: 'report-edit-cancel',
            class: 'btn btn-default glyphicon glyphicon-remove report-edit-cancel'
  end

  #
  # Show a report criteria field
  def report_criteria_field(name, config, value, options = {})
    return nil if config.is_a? String

    unless config.is_a? OptionConfigs::SearchAttributesConfig::NamedConfiguration
      raise FphsException, "Bad report field config configured: #{config}"
    end

    return unless report_criteria_show_if(name, config, value, options)

    value ||= report_field_default config
    main_field = label_tag("search_attrs_#{name}", config.label || name.to_s.humanize(keep_id_suffix: true).captionize)
    main_field += report_criteria_multiple_field(name, config, value, options) ||
                  report_criteria_dropdown_field(name, config, value, options) ||
                  report_criteria_text_field(name, config, value, options)

    main_field
  end

  private

  # Whether the current admin may edit admin-controlled report targets.
  # @return [Boolean]
  def admin_can_manage_report_admin_tables?
    current_admin&.can_admin?(:reports_edit_admin_tables)
  end

  # Resolve the model used by the report's edit configuration.
  # @return [Class, nil]
  def report_edit_model
    @report.edit_model_class(table_name: params[:table_name])
  end

  # Whether the current admin may edit the resolved report target.
  # @return [Boolean]
  def report_admin_can_edit?
    current_admin &&
      (admin_can_manage_report_admin_tables? ||
       !@report.edit_model_requires_admin?(table_name: params[:table_name]))
  end

  # Whether the current admin may create the resolved report target.
  # @return [Boolean]
  def report_admin_can_create?
    current_admin &&
      (admin_can_manage_report_admin_tables? ||
       !@report.edit_model_requires_admin?(table_name: params[:table_name]) ||
       @report.edit_model_allows_restricted_admin_create?(table_name: params[:table_name]))
  end

  # Whether the authenticated user may edit the accessible report target.
  # @return [Boolean]
  def report_user_can_edit?
    !current_admin &&
      @report.can_access?(current_user) &&
      !@report.edit_model_requires_admin?(table_name: params[:table_name]) &&
      current_user&.can?(:edit_report_data)
  end

  # Whether the authenticated user may create the accessible report target.
  # @return [Boolean]
  def report_user_can_create?
    !current_admin &&
      @report.can_access?(current_user) &&
      current_user&.can?(:create_report_data) &&
      (!@report.edit_model_requires_admin?(table_name: params[:table_name]) ||
        @report.edit_model_allows_restricted_admin_create?(table_name: params[:table_name]))
  end

  #
  # Get the report field default value from the configuration
  # @param [OptionConfigs::SearchAttributesConfig::NamedConfiguration] config
  # @return [Object]
  def report_field_default(config)
    FieldDefaults.calculate_default(@report, config.default, config.type)
  end

  #
  # Set up the options for a select field, if the config says this is a select field,
  # otherwise return nil
  # @param [OptionConfigs::SearchAttributesConfig::NamedConfiguration] config
  # @param [Object] value - the field value
  # @return [#options_for_select | nil]
  def report_criteria_use_dropdown_options(config, value)
    classification_class = Classification.get_classification_type_by name: config.type

    if classification_class.respond_to?(:all_name_value_enable_flagged)
      if config.item_type == 'all'
        type_filter = nil
      elsif config.item_type
        type_filter = { item_type: config.item_type }
      elsif config.conditions
        type_filter = config.conditions
      end

      if config.disabled || !@report_page
        type_filter ||= {}
        type_filter[:disabled] = false
      end

      options_for_select(classification_class.all_name_value_enable_flagged(type_filter), value)
    elsif config.type == 'defined_selector'
      item_type, field_name = config.defined_selector.split('/')
      opts = Classification::GeneralSelection.selector_with_config_overrides(item_type:,
                                                                             field_name:)
      opts = opts.map { |r| [r[:name], r[:value]] }
      options_for_select(opts || [], value)
    elsif config.type == 'config_selector'
      options_for_select(config.selections || [], value)
    elsif config.type == 'select_from_model'
      # Get the model by the configured resource name
      def_value = value
      resource_name = config.resource_name
      res = Resources::Models.find_by(resource_name:) if resource_name
      raise FphsException, "No resource matches resource_name in report criteria: #{resource_name}" unless res

      # Use the configuration of selections to define which fields to pull as the options
      # The selections configuration is "<label field>: <value field>"
      # For example, for a data dictionary variable, this might be "study: study"
      fields = config.selections || { id: :id }
      model = res[:model]

      label = fields.keys.first
      value = fields.values.first

      # Make sure we can't call any arbitrary method on the model
      valid_attrs = model.attribute_names + ['data']
      unless label.to_s.in?(valid_attrs) && value.to_s.in?(valid_attrs)
        raise FphsException,
              "Invalid attribute requested #{label}: #{value}"
      end

      selections = model.distinct.reorder('')
      selections = selections.active if selections.attribute_names.include? 'disabled'
      selections = selections.where(config.conditions) if config.conditions

      apply_order = config.options&.dig('order')
      selections = selections.order(apply_order) if apply_order

      selections = if label.to_s == 'data' || value.to_s == 'data'
                     # Map rather than pluck so we can get the data attribute successfully
                     selections.map do |r|
                       [r.send(label), r.send(value)]
                     end
                   elsif config.group_by
                     group_field = config.group_by.to_s
                     unless group_field.in?(valid_attrs)
                       raise FphsException, "Invalid group_by attribute: #{group_field}"
                     end

                     raw = selections.pluck(group_field, label, value)
                     raw.map { |g, l, v| ["#{g}|#{l}", v] }
                   else
                     selections.pluck(label, value)
                   end

      # NOTE: #uniq is called twice below on purpose, first to hugely limit large tables,
      # then second to merge what were previously nils that have become empty strings,
      # with the values that were actually empty strings
      selections = selections.uniq

      # Handle pluck returning only a single value for each result if the same
      # attribute for label and value are specified
      selections = selections.map { |a| [a, a] } unless selections.first.is_a?(Array)
      selections = selections.map { |a| [a.first.to_s, a.last.to_s] }
                             .uniq
      selections = selections.sort { |x, y| x.first <=> y.first } unless apply_order

      got_bar = selections.find { |s| s.first.include?('|') }
      return grouped_options_for_select(record_results_grouping(selections, '|'), def_value) if got_bar

      options_for_select(selections, def_value)
    end
  end

  #
  # The markup for a multiple entry field, or nil if this is not a multiple entry field
  # @param [String | Symbol] name - HTML field name
  # @param [OptionConfigs::SearchAttributesConfig::NamedConfiguration] config
  # @param [Object] value - the field value
  # @param [Hash] options - field options
  # @return [String | nil]
  def report_criteria_multiple_field(name, config, value, options)
    return unless ['multiple', 'multiple-regex'].include?(config.multiple)

    use_dropdown = report_criteria_use_dropdown_options(config, value)
    if use_dropdown
      options.merge!(multiple: true)
      main_field = select_tag("search_attrs[#{name}]", use_dropdown, options)
    else
      options.merge!(
        type: config.type,
        class: 'form-control no-auto-submit multivalue-field-single',
        data: { attribute: name },
        placeholder: '(single value)',
        id: "multiple_attrs_#{name}"
      )

      main_field = text_field_tag("multiple_attrs[#{name}]", '', options)
      main_field += link_to('+', "add_multiple_attrs[#{name}]", data: { attribute: name },
                                                                class: 'btn btn-default add-btn multivalue-field-add',
                                                                title: 'add to search')
      v = value
      v = value.join("\n") if value.is_a? Array
      main_field += text_area_tag("search_attrs[#{name}]", v, class: 'auto-grow multivalue-field-vals',
                                                              placeholder: '(multiple values on separate lines)')

    end
    main_field
  end

  #
  # The markup for a single dropdown field, or nil if this is not a single dropdown field
  # @param [String | Symbol] name - HTML field name
  # @param [OptionConfigs::SearchAttributesConfig::NamedConfiguration] config
  # @param [Object] value - the field value
  # @param [Hash] options - field options
  # @return [String | nil]
  def report_criteria_dropdown_field(name, config, value, options)
    use_dropdown = report_criteria_use_dropdown_options(config, value)
    return unless use_dropdown

    options.merge!(include_blank: 'select', class: 'form-control')
    select_tag("search_attrs[#{name}]", use_dropdown, options)
  end

  #
  # The markup for a simple text field, which has an HTML5 type matching the config type
  # @param [String | Symbol] name - HTML field name
  # @param [OptionConfigs::SearchAttributesConfig::NamedConfiguration] config
  # @param [Object] value - the field value
  # @param [Hash] options - field options
  # @return [String | nil]
  def report_criteria_text_field(name, config, value, options)
    options.merge!(type: config.type, class: 'form-control')
    text_field_tag("search_attrs[#{name}]", value, options)
  end

  #
  # Options for select for a "select from model" resource names drop down
  # @return [options_for_select]
  def select_from_model_resource_name_options
    # The shared definition token covers definition changes within the same second as the registry update
    cache_key = "select_from_model_resource_name_options-#{Resources::Models.updated_at}-" \
                "#{Dynamic::DefinitionCacheVersion.token}"
    Rails.cache.fetch(cache_key) do
      res = Resources::Models.all.values
                             .reject { |r| r.option_type }
                             .map { |r| ["#{r[:type]} - #{r[:model].human_name}", r[:resource_name]] }
                             .uniq
      options_for_select res
    end
  end

  def report_criteria_show_if(name, config, value, options)
    return true unless config.show_if

    d = @report.attributes
               .merge(@runner.data_reference.substitution_data)
               .merge(criteria_field: name, criteria_value: value, criteria_options: options)
    res = Formatter::Substitution.substitute(config.show_if, data: d, ignore_missing: :show_tag)
    res&.strip&.present?
  end
end
