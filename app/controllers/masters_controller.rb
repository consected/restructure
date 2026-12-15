# frozen_string_literal: true

class MastersController < UserBaseController
  before_action :init_vars

  before_action :authorized?, only: %i[new create]

  helper_method :embedded_report

  attr_accessor :embedded_report

  include MasterSearch
  include Fphs::PlayerActionHandler

  ResultsLimit = Master.results_limit

  def index
    # search_params
    if search_params.nil? || search_params.empty?
      @no_masters = true
      redirect_to namespaced_app_path('/masters/search/')
      return
    end

    @search_type = params[:mode]
    @search_type = 'ADVANCED' if @search_type.blank?

    run @search_type
  end

  def show
    @master = Master.find_with params, access_by: current_user
    return not_found unless @master

    req_type = params[:type]
    if req_type && Master.crosswalk_attr?(req_type) && params[:id]
      # The requested type is a master crosswalk attribute.
      @ext_id = @master.attributes[req_type]
      @ext_field = req_type
    elsif req_type && Master.alternative_id?(req_type) && params[:id]
      # The requested type is a master crosswalk attribute.
      @ext_id = params[:id]
      @ext_field = req_type
    elsif params[:id]
      # Not a crosswalk, so the id is a Master id
      @master_id = @master.id
    end
    @master.current_user ||= current_user

    @no_search = app_config_set(:no_search_in_master_record)

    # Allow return of a simple JSON master
    respond_to do |format|
      format.html { search }
      format.json { render json: { master: @master } }
    end
  end

  #
  # Search action for search forms and structured URL query strings.
  #
  # A list of master IDs may be passed in, with the param *nav_q_id*. This is typically
  # used to display the set of master records displayed in a previous search when the
  # user refreshed the page.
  # If the app config :prevent_reload_master_list is set, do not reload
  # the list of masters that were displayed from a previous search. In some scenarios this
  # list will be out of date, or confusing to users.
  #
  # An external ID (or master crosswalk ID) may be used to search instead, using the params
  # external_id[id], external_id[field]. The 'field' param names the alternative ID to use.
  # Alternatively, the #show action handles params[:type] for crosswalk attributes and
  # external identifier attributes via the URL format /masters/<value>?type=<attr>.
  #
  # params[:external_id] - we have an external_id parameter, use this to search
  # params[:nav_q_id] - if not an external_id instead search by master id
  # params[:req_format] - determines the result format. 'reg' for UI, alternatively 'csv' or 'json'
  # If the method build_associations_for_searches is available, use this to setup appropriate
  # associations to support the search.
  def search
    pext = params[:external_id]

    if params[:nav_q_id].present?
      @master_id ||= params[:nav_q_id] unless app_config_text(:prevent_reload_master_list, nil)
      @requested_master = @master_id

    elsif pext
      @ext_field ||= pext[:field]
      named_id = pext.to_unsafe_h.select { |_k, v| v.present? }.first

      if @ext_field.present?
        @ext_id ||= pext[:id]
      elsif named_id
        @ext_field = named_id.first
        @ext_id ||= named_id.last
      end

      @requested_master = Master.find_with_alternative_id(@ext_field, @ext_id, current_user) if @ext_field && @ext_id
    end

    # What format is being requested. If nothing is specified, 'reg' indicates a UI search result
    @master_req_format = params[:req_format] || 'reg'

    @master = Master.new

    # Build supporting search associations if the method is available
    build_associations_for_searches if respond_to? :build_associations_for_searches

    render :search
  end

  def new
    @master = Master.new_master_record current_user

    # For admin sample forms, render just the form partial without layout
    if params[:admin_sample] == 'true'
      render partial: 'form', layout: false
    else
      render :new
    end
  end

  #
  # Create a master record, optionally with an embedded item and additional
  # associated records. All records are created within a single database
  # transaction — if any record fails validation the entire operation rolls back.
  #
  # For API (JSON) requests, the request body should be structured as:
  #
  #   {
  #     "master": {
  #       "embedded_item": { <first create_master_with item attributes> },
  #       "associations": {
  #         "<association_name>": {
  #           "0": { <record attributes> },
  #           "1": { <record attributes> }
  #         }
  #       }
  #     }
  #   }
  #
  # Association names must match valid Master has_many associations
  # (e.g. player_contacts, addresses, scantrons, dynamic_model__<table_name>).
  #
  # On success returns JSON: { "master": { ... } }
  # On failure returns JSON: { "message": "Error creating Master Record: ..." }
  def create
    begin
      if Rails.env.test? && params[:commit] == 'Create Empty Master'
        # Test an edge case that requires a completely empty master record to be created, without Player Info
        @master = Master.create_master_record current_user, empty: true
      else
        # Unfortunately there is no easy way to force the create request to fail for the purposes of testing
        # Therefore we provide a way to force an apparent failure in the test environment.
        # This is necessary in order to allow testing of what appears to be a false positive for this action in Brakeman
        unless Rails.env.test? && params[:testfail] == 'testfail'
          mp = params[:master]
          wep = mp[:embedded_item] if mp&.key?(:embedded_item)
          associated = extract_association_params(mp)
          @master = Master.create_master_record current_user, with_embedded_params: wep,
                                                              with_associated_params: associated
        end
      end
    rescue ActiveRecord::RecordInvalid => e
      @master_create_error = e.message
    end

    respond_to do |format|
      format.html do
        if @master&.id
          redirect_to master_path(@master.id), notice: "Created Master Record with ID #{@master.id}"
        else
          error_msg = @master_create_error || Application.record_error_message(@master)
          redirect_to new_master_url, notice: "Error creating Master Record: #{error_msg}"
        end
      end
      format.json do
        if @master&.id
          render json: { master: @master }
        else
          error_msg = @master_create_error || Application.record_error_message(@master)
          render json: { message: "Error creating Master Record: #{error_msg}" }, status: 400
        end
      end
    end
  end

  private

  def init_vars
    instance_var_init :master
    instance_var_init :id
  end

  def search_params
    # Return a plain Hash for downstream search/WHERE-clause building only.
    # Use to_unsafe_h rather than permit! so the params object itself is not
    # marked as permitted, preserving guardrails against any accidental
    # mass-assignment if these params are read elsewhere in the request.
    p = params.except(:utf8, :controller, :action).to_unsafe_h
    p = params_nil_if_blank p
    p = params_downcase p
    logger.debug "Screened params: #{p.inspect}"
    p
  end

  def authorized?
    return true if current_user.can? :create_master

    not_authorized
  end

  #
  # Extract association params from the master params hash.
  # Reads from the `associations` key, which namespaces all associated record
  # params clearly separate from master-level params.
  # Each key within `associations` must be a valid Master association name.
  # @param [ActionController::Parameters] master_params - the params[:master] hash
  # @return [Hash] association_name => nested record params
  def extract_association_params(master_params)
    return {} unless master_params&.key?(:associations)

    associations = master_params[:associations]
    return {} unless associations

    assoc_params = {}
    all_assocs = Master.get_all_associations

    associations.each_key do |key|
      key_s = key.to_s
      next unless all_assocs.include?(key_s)

      assoc_params[key_s] = associations[key]
    end

    assoc_params
  end
end
