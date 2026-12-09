# frozen_string_literal: true

module TemplateSessionSupport
  # Read the per-session salt emitted by _setup_app and use a harmless suffix accepted by PagesController.
  def template_session_key
    "#{template_session_salt}.spec"
  end

  def template_session_salt
    current_response = response if respond_to?(:response)
    current_request = current_response&.request
    current_session = current_request&.session
    salt = current_session[:template_config_salt] if current_session
    if salt.blank?
      get '/masters/search'
      salt = response.request.session[:template_config_salt]
    end
    raise 'Unable to read a template session salt from the current session' if salt.blank?

    salt
  end

  def template_session_key_from_page(body)
    salt = body.match(/_fpa\.state\.template_config_salt\s*=\s*["']([0-9a-f]{16})["']/)&.[](1)
    raise 'Expected the page to expose its template config session salt' if salt.blank?

    "#{salt}.spec"
  end

  def template_request_url(token, session_key: template_session_key)
    "/pages/#{token}/template?s=#{CGI.escape(session_key)}"
  end
end
