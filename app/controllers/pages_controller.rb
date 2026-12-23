# frozen_string_literal: true

class PagesController < ApplicationController
  before_action :authenticate_user_or_admin!
  include AppTypeChange

  prepend_before_action :redirect_admin_root_to_home, only: :index
  skip_before_action :setup_current_app_type, only: :admin_home
  before_action :authenticate_admin!, only: :admin_home

  #
  # Will redirect to the home page specified in the logo_link (which may cause a change in app type)
  # If logo_link is not set it will redirect to the root path.
  def home
    return redirect_to '/' unless current_user && !current_admin

    home_url = app_config_text(:logo_link, '/masters/search')
    destination = namespaced_app_path(home_url)
    destination = "#{request.script_name}/masters/search" if destination == "#{request.script_name}/"
    redirect_to destination
  end

  #
  # If a user is logged in (but not as an admin):
  #   Redirect to the home page specified in the app_home_url. If this is not set, it will redirect to the logo_link,
  #   with a possible change in app type. If neither is set, it will redirect to /masters index.
  # If the user is not logged in, or is logged in as an admin:
  #   it will redirect to the root path.
  def app_home
    return redirect_to '/' unless current_user && !current_admin

    home_url = app_config_text :app_home_url, app_config_text(:logo_link, '/masters')
    destination = namespaced_app_path(home_url)
    destination = "#{request.script_name}/masters/search" if destination == "#{request.script_name}/"
    redirect_to destination
  end

  #
  # If a user is logged in (but not as an admin):
  #   it will redirect to the home page specified in the logo_link (which may cause a change in app type),
  #   and if logo_link is not set it will redirect to the /masters index.
  # If the user is not logged in, or is logged in as an admin:
  #   Render the admin panel index page
  def index
    if current_user && !current_admin
      home_url = app_config_text(:logo_link, masters_search_path)
      redirect_to namespaced_app_path(home_url)
      return
    end
    redirect_to_admin_panel
  end

  def admin_home
    redirect_to_admin_panel
  end

  #
  # Simple action to refresh the session timeout and return the application version.
  def show
    # Keep the legacy route for existing callers; new code should use /app_version.
    if params[:id] == 'version'
      render json: { version: Application.version }
    else
      not_found
    end
  end

  #
  # Get the masters index page, which loads all the templates for the app
  # Will try to rely on the browser cache if the reported etag is up to date.
  # Will return blank content if not logged in.
  def template
    return not_authorized unless current_user || current_admin

    # Keep the legacy key for template URL/ETag rotation; extra rotations there are harmless.
    template_cache_version_key = helpers.partial_cache_key(:master__search_results_template)
    # The body embeds the session's CSP nonce, so the browser must not reuse it for another sign-in (issue #1660).
    # The client adds its session key (_fpa.template_config_session_key) to the URL as `s`, giving each session its
    # own URL and ETag. `s` is only trusted when it starts with this session's salt, so a missing or foreign `s` is
    # never browser cached. (The template_config endpoints use `s` purely as a cache buster and do not validate it.)
    session_salt = session[:template_config_salt]
    session_key = params[:s]
    valid_session_key = session_salt.present? && session_key.is_a?(String) &&
                        session_key.start_with?("#{session_salt}.")
    etag = Digest::SHA256.hexdigest([template_cache_version_key, session_key].to_json)
    if current_user
      current_version = helpers.template_version
      if params[:id].present? && params[:id] == current_version && valid_session_key
        if params[:rebuild] == 'true'
          Rails.cache.delete(helpers.master_templates_skeleton_cache_key)
          prevent_cache
        else
          set_browser_cache(max_age: Settings::TemplateBrowserCacheSeconds, must_revalidate: true)
          return unless stale?(etag: etag)
        end
      else
        prevent_cache
      end

      Application.refresh_dynamic_defs
      render partial: 'masters/cache_search_results_template'
    else
      render plain: ''
    end
  end

  private

  def no_action_log
    true
  end

  def ignore_temp_password_for
    %w[show template]
  end

  def redirect_admin_root_to_home
    return unless current_admin

    redirect_to unprefixed_admin_home_path
  end

  def unprefixed_admin_home_path
    return admin_home_path unless request.env.key?('restructure.app_type_base_script_name')

    admin_home_path(script_name: request.env['restructure.app_type_base_script_name'])
  end

  def redirect_to_admin_panel
    @is_admin_index = true
    @app_type ||= helpers.admin_app_type
    @server_info = Admin::ServerInfo.new(current_admin)
    render 'index', layout: 'admin_application'
  end
end
