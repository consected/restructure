# frozen_string_literal: true

# Devise failure app for the :user scope. Adds a distinguishing response header when the failed
# request carried API user_email/user_token credentials (as params or X-User-* headers), so API
# clients can tell "reached the API authenticator, but the credentials were wrong" apart from an
# ordinary unauthenticated browser request.
class ApiAwareFailureApp < Devise::FailureApp
  def respond
    if request.env['restructure.app_type_ref'].present?
      request.env['SCRIPT_NAME'] = request.env['restructure.app_type_base_script_name'].to_s
    end

    headers['X-ReStructure-Error'] = 'api-token-authentication-failed' if api_token_authentication_attempted?
    super
  end

  private

  def attempted_path
    original_path = request.env['restructure.app_type_original_path']
    return super unless original_path

    base_script_name = request.env['restructure.app_type_base_script_name'].to_s
    query = request.env['restructure.app_type_original_query'].presence
    namespaced_location = [base_script_name + original_path, query].compact.join('?')
    return namespaced_location if api_token_authentication_attempted?

    scope = request.env['warden.options']&.dig(:scope)
    if scope && (session = request.env['rack.session'])
      # Devise consumes its stored location at sign-in; keep this copy for OTP setup redirects.
      session["#{scope}_app_type_return_to"] = namespaced_location
    end
    namespaced_location
  end

  def api_token_authentication_attempted?
    ApiTokenHeaderAuth.api_token_authentication_present?(request)
  end
end
