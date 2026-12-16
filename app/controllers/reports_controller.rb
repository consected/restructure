# frozen_string_literal: true

class ReportsController < UserBaseController
  include MasterSearch

  before_action :authenticate_user_or_admin!
  before_action :index_authorized?, only: [:index]
  before_action :setup_report, only: [:show]
  before_action :setup_editable_report, only: %i[edit update new create]
  before_action :authorize_report_edit, only: %i[edit update]
  before_action :authorize_report_create, only: %i[new create]
  before_action :set_editable_instance_from_id, only: %i[edit update]
  before_action :set_instance_from_build, only: %i[new create]
  before_action :set_master_and_user, only: %i[create update]
  after_action :clear_results, only: %i[show run]

  helper_method :filters, :filters_on, :index_path, :permitted_params, :filter_params_permitted, :filter_params,
                :search_attrs_params_hash, :embedded_report, :object_instance
  ResultsLimit = Master.results_limit

  NotPermittedParams = %i[user_id created_at updated_at tracker_id tracker_history_id admin_id].freeze
  # "params" used to control forms and not to be used as search attributes
  ControlParams = %i[get_filter_previous add_to_list update_list remove_from_list id table_name
                     schema_name table_fields part report_id search_attrs embed no_run csv_blank
                     view_context commit force_run ids_filter_previous
                     controller action id format].freeze

  attr_accessor :failed

  # List of available reports
  def index
    @no_masters = true

    pm = @all_reports_for_user = Report.enabled

    # Allow an admin to see reports in a filtered item_type, even if the associated user
    # does not have access to any reports of that type.
    if current_admin && params[:filter].present? && params[:filter][:item_type].present?
      @admin_list_item_type = params[:filter][:item_type]
    else
      pm = pm.for_user(current_user)
    end

    pm = filtered_primary_model(pm)

    @simple_view = params[:simple_view] == 'true'
    @reports = pm.ordered_for_display
    @reports = @reports.reject { |r| r.report_options.list_options.hide_in_list }

    respond_to do |format|
      format.html { render :index }
      format.all { render json: @reports.as_json(except: %i[created_at updated_at id admin_id user_id]) }
    end
  end

  # Run report
  def show
    return not_authorized unless current_admin || @report.can_access?(current_user)

    @results_target = 'master_results_block'

    setup_data_reference_request

    return if failed

    @view_context = params[:view_context].blank? ? nil : params[:view_context].to_sym

    if params[:commit] == 'count'
      @no_masters = true
      @runner.count_only = true
    end

    @force_run = params[:force_run] == 'true'

    unless (@report.searchable || show_authorized?) && (current_admin || @report.can_access?(current_user))
      @no_masters = true
      return
    end

    set_search_attrs
    @force_view_as = params[:force_view_as] if current_admin && params[:force_view_as].present?

    if params[:search_attrs].present? && !no_run && (params[:commit].present? || params[:format].present?)
      # Search attributes or data reference parameters have been provided
      # and the query should be run
      begin
        @results = @runner.run(search_attrs_params_hash, current_admin)

        if params[:commit] == 'search'
          # Based on the results for the report, the MasterHandler uses the ids returned to
          # get the results as a masters search, allowing it to be viewed as a search rather
          # than tabular report.
          run 'REPORT'
          return
        end
      rescue ActiveRecord::PreparedStatementInvalid => e
        handle_bad_search_query(e)
        return
      end

      return unless show_authorized? == true

      respond_to do |format|
        format.html do
          if view_mode == 'results'
            render partial: 'results'
          else
            @report_criteria = true
            show_report
          end
        end
        format.json do
          render_json
        end
        format.csv do
          send_csv
        end
        format.text do
          render_text
        end
      end

      @master_ids = @results.map { |r| r['master_id'] } if @results
    elsif params[:get_filter_previous]
      return unless show_authorized? == true

      @no_masters = true
      render partial: 'filter_on'
    else
      @no_masters = true
      @runner.search_attr_values = search_attrs_params_hash

      begin
        respond_to do |format|
          format.html do
            if view_mode == 'form'
              render partial: 'form'
            else
              return unless show_authorized? == true

              @report_criteria = true
              show_report
            end
          end
          format.json do
            render_json
          end
          format.csv do
            send_csv
          end
        end
      rescue StandardError => e
        raise e
      end
    end
  end

  def edit
    render partial: 'edit_form'
  end

  def new
    render partial: 'edit_form'
  end

  def update
    clean_secure_params
    set_report_item_admin
    translation_errors = translate_report_params_to_persistable
    @report_item.force_save! if current_admin && @report_item.respond_to?(:force_save!)
    @report_item.updated_from_report! if @report_item.respond_to?(:updated_from_report!)
    if translation_errors.empty? && @report_item.update(secure_params)
      refresh_updated_data
      render json: report_item_response
    else
      add_translation_errors(translation_errors)
      logger.warn "Error updating #{@report_item}: #{@report_item.errors.inspect}"
      flash.now[:warning] = "Error updating #{@report_item}: #{error_message}"
      # edit form will continue to be displayed - return the error for JS flash
      render json: object_instance.errors, status: :unprocessable_entity
    end
  end

  def create
    set_report_item_admin
    translation_errors = translate_report_params_to_persistable
    @report_item.force_save! if current_admin && @report_item.respond_to?(:force_save!)
    if translation_errors.empty? && @report_item.save
      refresh_updated_data
      render json: report_item_response
    else
      add_translation_errors(translation_errors)
      logger.warn "Error creating #{@report_item}: #{@report_item.errors.inspect}"
      flash.now[:warning] = "Error creating #{@report_item}: #{error_message}"
      # as for update, the form stays displayed and the client shows the errors from the 422 response
      render json: object_instance.errors, status: :unprocessable_entity
    end
  end

  def add_to_list
    atl_params = params[:add_to_list]
    list = Reports::ReportList.setup atl_params[:list_name], atl_params[:items], current_user

    n = list.add_items_to_list

    res = { flash_message_only: "Added #{n} #{'item'.pluralize(n)} to the list" }
    render json: res
  end

  def update_list
    atl_params = params[:update_list]
    list = Reports::ReportList.setup atl_params[:list_name], atl_params[:items], current_user

    n = list.update_items_in_list

    res = { flash_message_only: "Updated #{n} #{'item'.pluralize(n)} in the list" }
    render json: res
  end

  def remove_from_list
    atl_params = params[:remove_from_list]
    list = Reports::ReportList.setup atl_params[:list_name], atl_params[:items], current_user

    ids = list.remove_items_from_list
    n = ids.length

    render json: { flash_message_only: "Removed #{n} #{'item'.pluralize(n)} from the list.", removed_id: ids }
  end

  protected

  # Allows edit fields to reference the report
  def object_instance
    @report_item
  end

  def no_create
    true
  end

  def set_master_and_user
    return unless @report_item

    if @report_item.respond_to?(:master) && !@report_item.class.no_master_association
      @master = @report_item.master

      # Specifically, if an edited report item did not previously have a master_id set, but now will have,
      # ensure the current user can be set appropriately.
      if !@master && secure_params[:master_id].present?
        @report_item.master_id = secure_params[:master_id]
        @master = @report_item.master
      end

      @master.current_user = current_user if @master
    end

    if @report_item.respond_to?(:current_user=) &&
       (@report_item.new_record? || @report_item.class < HandlesUserBase)
      @report_item.current_user = current_user
    end

    write_forced_report_item_user
  end

  def set_instance_from_build
    build_with = begin
      secure_params
    rescue StandardError
      nil
    end

    @report_item = if (report_model.respond_to?(:no_master_association) && report_model.no_master_association) ||
                      !report_model.respond_to?(:master)
                     report_model.new(build_with)
                   else
                     @master.send(report_model.to_s.ns_underscore.pluralize).build(build_with)
                   end
  end

  # :id parameter can be either an integer ID, or a string, which looks up a item_type__short_name
  # By default it uses the params[:id] for the id, but specifying id as the argument will use this instead
  # @param id [(optional) Intger | String]
  def setup_report(id = nil)
    id ||= params[:id]
    redirect_to :index if id.blank?
    @report = Report.find_by_id_or_resource_name(id)
    @report.current_user = current_user
    @runner = @report.runner
  end

  def setup_data_reference_request
    table_name = params[:table_name]
    schema_name = params[:schema_name]
    table_fields = '*' if params[:table_fields].blank?

    return unless table_name && schema_name

    unless current_admin || current_user.can?(:view_data_reference)
      self.failed = true
      not_authorized
      return
    end

    @runner.data_reference.init(table_name:,
                                schema_name:,
                                table_fields:)
  end

  def show_report
    @runner.search_attr_values ||= search_attrs_params_hash
    @report_page = !embedded_report

    if embedded_report
      @results_target = 'embed_results_block'
      render partial: 'show'
    else
      render :show
    end
  end

  def error_message
    res = ''
    @report_item.errors.full_messages.each do |message|
      res += '; ' unless res.blank?
      res += message.to_s
    end
    res
  end

  def filters_on
    [:item_type]
  end

  def filters
    cats = if @all_reports_for_user
             @all_reports_for_user.pluck(:item_type).compact.uniq
           else
             Report.categories
           end

    r_cat = cats.map { |g| [g, g.to_s.humanize] }

    { item_type: r_cat.to_h }
  end

  def filter_defaults
    { item_type: app_config_text(:default_report_tab, nil) }
  end

  def connection
    @connection ||= ActiveRecord::Base.connection
  end

  def clear_results
    # Needed to help control memory usage, according to PG:Result documentation
    @results&.clear
  end

  #
  # Allow users to view a report if they have user access control
  # read / general / view_reports or view_report_not_list
  # @return [true | nil] <description>
  def show_authorized?
    return true if current_admin
    return true if current_user.can?(:view_report_not_list) || current_user.can?(:view_reports)

    self.failed = true
    not_authorized
    throw(:abort)
  end

  #
  # Allow users to see index of reports if they have user access control
  # read / general / view_reports
  # @return [true | nil] <description>
  def index_authorized?
    return true if current_admin
    return true if current_user.can?(:view_reports)

    self.failed = true
    not_authorized
    throw(:abort)
  end

  def index_path(par)
    reports_path par
  end

  def handle_bad_search_query(exception)
    logger.info "Prepared statement invalid in reports_controller (#{search_attrs_params_hash}) show: " \
                "#{exception.inspect}\n#{exception.backtrace.join("\n")}"
    @results = nil
    @no_masters = true
    flash.now[:danger] = "Generated SQL invalid.\n#{@runner.sql}\n#{exception}"
    respond_to do |format|
      format.html do
        if view_mode == 'results'
          render plain: "Generated SQL invalid.\n#{@runner.sql}\n#{exception}", status: 400
        else
          show_report
        end
      end
      format.json do
        return general_error 'invalid query for report. Please check search fields or try to run the report again.'
      end
    end
  end

  def view_mode
    params[:part]
  end

  ### For editable reports

  # Halt the request unless the current identity may edit the resolved report target.
  # @return [void]
  def authorize_report_edit
    return if report_edit_authorized?

    not_authorized
  end

  # Halt the request unless the current identity may create a resolved report target.
  # @return [void]
  def authorize_report_create
    return if report_create_authorized?

    not_authorized
  end

  # Check edit access for the current report and its resolved edit model.
  # @return [Boolean]
  def report_edit_authorized?
    return false unless @report.editable_data? && report_model

    if current_admin
      admin_can_manage_report_admin_tables? || !@report.edit_model_requires_admin?
    else
      @report.can_access?(current_user) &&
        !@report.edit_model_requires_admin? &&
        current_user.can?(:edit_report_data)
    end
  end

  # Check create access for the current report and its resolved edit model.
  # @return [Boolean]
  def report_create_authorized?
    return false unless @report.creatable_data? && report_model

    if current_admin
      admin_can_manage_report_admin_tables? ||
        !@report.edit_model_requires_admin? ||
        @report.edit_model_allows_restricted_admin_create?
    else
      @report.can_access?(current_user) &&
        current_user.can?(:create_report_data) &&
        (!@report.edit_model_requires_admin? || @report.edit_model_allows_restricted_admin_create?)
    end
  end

  # Whether the current admin is unrestricted or has the report admin-table capability.
  # @return [Boolean]
  def admin_can_manage_report_admin_tables?
    current_admin&.can_admin?(:reports_edit_admin_tables)
  end

  # Set the acting admin or directly stamp admin_id when the target requires it.
  # @return [void]
  def set_report_item_admin
    return unless admin_can_manage_report_admin_tables?

    if @report_item.class < AdminHandler && @report_item.respond_to?(:current_admin=)
      @report_item.current_admin = current_admin
    elsif @report_item.has_attribute?(:admin_id)
      @report_item.write_attribute(:admin_id, current_admin.id)
    end
  end

  # Attribute a new user-backed record, or a raw report update, to the authenticated user.
  # This is required because force_save! bypasses HandlesUserBase ownership callbacks.
  # @return [void]
  def write_forced_report_item_user
    raw_report_model = @report_item.class < ReportBase
    handled_user_model = @report_item.class < HandlesUserBase && @report_item.new_record?
    return unless raw_report_model || handled_user_model
    return if @report_item.class < AdminHandler
    return unless @report_item.has_attribute?(:user_id)

    @report_item.write_attribute(:user_id, current_user.id)
  end

  def permitted_params
    @permitted_params = @report.edit_fields

    @permitted_params = refine_permitted_params(@permitted_params)
  end

  #
  # Permitted parameters for strong param whitelist are generated based on
  # the "edit field" configuration.
  # Ensure that database columns that are defined as array type can receive
  # arrays in the permitted params by checking the actual column definition
  # and changing the permitted param to an array if necessary
  # @param [Array] param_list - the standard list of params to allow
  # @return [Array] the refined resulting permitted params definition
  def refine_permitted_params(param_list)
    res = param_list.dup

    # Fields that Handler converts from submitted text
    text_fields = Dynamic::FieldEditAs::Handler.text_field_names(report_model_field_options, report_model.column_names)

    ms_keys = res.select { |a| report_model.columns_hash[a.to_s]&.array }
    ms_keys.each do |k|
      res.delete(k)
      res << (permit_as_scalar?(k, text_fields) ? k : { k => [] })
    end

    res
  end

  # A text field is submitted as a single string (for example, the multi_editable_choices textarea), so it is
  # permitted as a scalar. An array submitted for it is permitted as an array, and is saved as submitted.
  # @param [Symbol, String] key - the field name
  # @param [Array<String>] text_fields - fields converted from submitted text
  # @return [Boolean]
  def permit_as_scalar?(key, text_fields)
    text_fields.include?(key.to_s) && !params.dig(report_params_holder, key).is_a?(Array)
  end

  # Field options of the report's edit model class, used to decide which fields are translated on save
  # @return [Hash]
  def report_model_field_options
    report_model.try(:default_options)&.field_options || {}
  end

  def secure_params
    @secure_params ||= params.require(report_params_holder).permit(*permitted_params)
  end

  # Names of the json/jsonb columns of the report's edit model, so the edit response can show their values as JSON text
  def json_field_names
    @report_item.class.columns_hash.values.select { |column| %i[json jsonb].include?(column.type) }.map(&:name)
  end

  # The edited item, with the HTML for cells that the results table shows as YAML or checkboxes, so the edited row
  # is shown in the same way as the table
  def report_item_response
    {
      report_item: @report_item,
      json_fields: json_field_names,
      cell_html: edited_cell_html
    }
  end

  # HTML for cells whose show_as is yaml or checkbox, from an explicit column show_as or an automatic view option.
  # The tag wrapping matches the results table, which uses the cell's html_tag.
  def edited_cell_html
    report_options = @report.report_options
    view_options = report_options.view_options
    explicit_show_as = report_options.column_options.show_as.to_h
    columns = @report_item.class.columns_hash
    edit_handler = Classification::SelectionOptionsHandler.new(user_base_object: @report_item)

    @report_item.attributes.each_with_object({}) do |(name, value), html|
      show_as = explicit_show_as[name] ||
                Reports::AutomaticShowAs.for_value(view_options, columns[name]&.type, value, column_name: name,
                                                   field_type: edit_handler.edit_as_field_type_for(name))
      next unless %w[yaml checkbox multi_editable_list multi_editable_choices].include?(show_as)

      cell = ReportResults::ReportsCommonResultCell.new(nil, value, name, nil, show_as, nil)
      tag = cell.html_tag
      html[name] = tag ? "<#{tag}>#{cell.view_content}</#{tag}>" : cell.view_content
    end
  end

  # Only apply translations for fields permitted for this report, so JSON columns outside its edit fields
  # cannot be written, and remove them from mass-assignment parameters so raw YAML cannot overwrite the converted value.
  # @return [Hash] field => message for each value that could not be translated. Those fields are not saved.
  def translate_report_params_to_persistable
    # Forms with no editable fields submit no record params, so there is nothing to translate
    return {} unless params.key?(report_params_holder)

    translation_errors = {}
    translated = Dynamic::FieldEditAs::Handler.new(@report_item, secure_params)
                                              .translate_to_persistable(errors: translation_errors)

    translated.each do |field, value|
      next unless secure_params.key?(field)

      @report_item.send("#{field}=", value)
      secure_params.delete(field)
    end

    # The raw text of a field that failed must not be mass assigned
    translation_errors.each_key { |field| secure_params.delete(field) }
    translation_errors
  end

  # Add translation errors to the item, so they are returned against their fields as validation errors are
  def add_translation_errors(translation_errors)
    translation_errors.each { |field, message| @report_item.errors.add(field, message) }
  end

  # Resolve the report and parameterized table before authorization runs.
  # @return [void]
  def setup_editable_report
    id = params[:report_id]
    setup_report id

    @report.substitute_table_name_and_fields(params)
  end

  # Load the requested editable item only after report authorization has succeeded.
  # @return [void]
  def set_editable_instance_from_id
    return if params[:id] == 'cancel' || params[:id].blank?

    id = params[:id]
    id = id.to_i
    @report_item = report_model.find(id)
    @id = @report_item.id
  end

  def report_model
    @report.edit_model_class
  end

  def report_params_holder
    report_model.to_s.ns_underscore.gsub('__', '_')
  end

  #
  # If the report options view_options.use_plain_attribute_names = true
  # then we use plain, top level attributes as search attributes.
  # Push these into the params to allow everything to function normally.
  def set_search_attrs
    return unless @report.report_options.view_options.use_plain_attribute_names

    if params[:search_attrs]
      Rails.logger.info 'search_attrs were received and used overriding view_options.use_plain_attribute_names'
      return
    end

    params[:search_attrs] = params.to_unsafe_h.except(*ControlParams)
  end

  #
  # Return the search_attrs as a plain Hash for query parameter binding only.
  # Uses to_unsafe_h rather than permit! so the params object retains its
  # unpermitted state and cannot be accidentally mass-assigned downstream.
  # If the search_attrs param is a string, just return it
  def search_attrs_params_hash
    @search_attrs_params_hash ||= if params[:search_attrs].blank? || params[:search_attrs] == '_use_defaults_'
                                    @runner.using_defaults = true
                                    { _use_defaults_: '_use_defaults_' }
                                  else
                                    params.require(:search_attrs).to_unsafe_h.dup
                                  end
  end

  def embedded_report
    @embedded_report ||= (params[:embed] == 'true')
  end

  def no_run
    @no_run ||= search_attrs_params_hash[:no_run] == 'true'
  end

  #
  # Update the updated or created report item to ensure the response shows correctly,
  # based on the user privileges and any selection options that need to be replaced
  def refresh_updated_data
    if @report_item.respond_to?(:master_id) && @report_item.respond_to?(:id)
      # Need to update the master_id manually, since it could have been set by a trigger
      res = @report_item.class.find(@report_item.id)
      @report_item.master_id = res.master_id if res.master_id
    end

    # Run through each column option and handle those that request 'choice_label'
    # to replace results that are selection based.
    sa = @report.report_options.column_options.show_as
    return unless sa

    sa.each do |col_name, show_as|
      cell_content = @report_item[col_name]
      next unless cell_content && show_as.in?(['choice_label', 'tags'])

      if cell_content.is_a? Array
        @report_item[col_name] = []
        cell_content.each do |cell_content_item|
          @report_item[col_name] << result_for_content_item(col_name, cell_content_item)
        end
      else
        @report_item[col_name] = result_for_content_item(col_name, cell_content)
      end
    end
  end

  #
  # Get a value to appear in a call, find the appropriate label(s) for a select or tag select item
  # @param [String] col_name
  # @param [Object] cell_content
  # @return [Object] - the value for the cell, or an individual item if an array element was passed in
  def result_for_content_item(col_name, cell_content)
    selection_options = helpers.selection_options_handler_for(@report_item.class.table_name)
    result = selection_options.label_for col_name, cell_content
    result = @report_item.send("#{col_name}_options") if result.nil? && @report_item.respond_to?("#{col_name}_options")
    result
  end

  def send_csv
    res_a = []

    blank_value = nil
    blank_value = '' if params[:csv_blank]

    if @results
      res_a << @results.fields.to_csv
      @results.each_row do |row|
        res_a << row.collect { |val| val || blank_value }.to_csv
      end
    end

    send_data res_a.join, filename: 'report.csv'
  end

  def render_json(show_as: nil)
    pto = @report.report_options.json_options
    show_as ||= pto.show_as || 'results_and_attributes'
    single_res = pto.single_result
    template = pto.template
    key_column = pto.key_column

    show_results = case show_as
                   when 'results_and_attributes'
                     {
                       results: @results,
                       search_attributes: @runner.search_attr_values.except(:ids_filter_previous)
                     }
                   when 'results_only'
                     @results
                   when 'row_template'
                     @results.map do |r|
                       Formatter::Substitution.substitute_into_template(template, r.to_h)
                     end
                   when 'key_template'
                     @results.to_h do |r|
                       [r[key_column], Formatter::Substitution.substitute_into_template(template, r.to_h)]
                     end
                   end

    show_results = show_results.first if single_res && show_results.is_a?(Array) && show_results.length <= 1

    render json: show_results
  end

  def render_text
    pto = @report.report_options.plain_text_options
    ct = pto.return_content_type || 'text/plain'
    linejoin = pto.line_join_string || "\n"
    line_pre = pto.line_prefix || ''
    line_suf = pto.line_suffix || ''
    coljoin = pto.column_join_string || '|'
    col_pre = pto.column_prefix || ''
    col_suf = pto.column_suffix || ''
    ht = pto.header_text || ''
    ft = pto.footer_text || ''
    template = pto.template

    resa = if template
             @results.map { |r| Formatter::Substitution.substitute(template, data: r) }
           elsif pto.results_column
             @results.map { |r| "#{col_pre}#{r[pto.results_column]}#{col_suf}" }
           else
             @results.map { |r| r.values.map { |c| "#{col_pre}#{c}#{col_suf}" }.join(coljoin) }
           end
    res = resa.map { |s| "#{line_pre}#{s}#{line_suf}" }.join(linejoin)
    res = "#{ht}#{res}#{ft}"
    render plain: res, status: 200, content_type: ct
  end

  #
  # Clean the secure params being used to create or update a record
  # by removing any params we don't want to be updated (NotPermittedParams)
  # and setting any fields that are an empty string to be null
  def clean_secure_params
    NotPermittedParams.each do |k|
      secure_params.delete(k)
    end

    secure_params.transform_values! { |v| v.is_a?(String) && v.empty? ? nil : v }
  end
end
