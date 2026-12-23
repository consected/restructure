# frozen_string_literal: true

# Request specs for GitHub issue consected/restructure#1620:
# "The help button in the nav bar shouldn't change when logged in as an admin".
#
# Checks which help library the nav help button leads to in each context:
#   - On user pages, an admin who is also logged in as a user still gets the user reference (app_reference),
#     redirected to the user's own app type introduction.
#   - On the admin index page and admin namespace pages, the button still leads to the admin reference.
#   - A user logged in without an admin gets app_reference on user pages (baseline).
#
# The examples follow the button as a browser would: GET its href, then check the path of the
# help page it redirects to.
require 'rails_helper'

RSpec.describe 'Nav help button library by context (issue #1620)', type: :request do
  include ModelSupport
  include AdminActionsSetup

  # The nav help button anchor in the current response
  # @return [Nokogiri::XML::Element]
  def nav_help_button
    link = response.parsed_body.at_css('.navbar-right a[data-target="#help-sidebar"]')
    expect(link).not_to be_nil, 'expected the nav help button in the navbar'
    link
  end

  # Follow the nav help button as a browser would, and return the path of the help page it leads to
  # @return [String] e.g. '/help/app_reference/ref_data/0_introduction'
  def path_from_nav_help_button
    get nav_help_button['href']
    expect(response).to have_http_status(:redirect)
    URI.parse(response.location).path
  end

  context 'when an admin is also logged in as a matching user' do
    before do
      @admin, = create_admin
      create_admin_matching_user
      sign_in @admin
      sign_in @user
    end

    it 'leads the user page help button to the user app type introduction, not admin_reference' do
      get '/masters/search'
      expect(response).to have_http_status(:ok)

      expected_path = namespaced_path(
        @user.app_type, "/help/app_reference/#{@user.app_type.name.id_underscore}/0_introduction"
      )
      expect(path_from_nav_help_button).to eq(expected_path)
    end

    it 'keeps the admin index page help button leading to admin_reference' do
      without_app_type_namespace!
      get '/admin/home'
      expect(response).to have_http_status(:ok)

      expect(path_from_nav_help_button).to start_with '/help/admin_reference/'
    end

    it 'keeps the help button leading to admin_reference on admin namespace pages' do
      get '/admin/reference_data'
      expect(response).to have_http_status(:ok)
      expect(request.script_name).to be_blank

      expect(path_from_nav_help_button).to start_with '/help/admin_reference/'
    end
  end

  context 'when only a user is logged in' do
    before do
      create_user
      sign_in @user
    end

    it 'leads the user page help button to the app_reference library' do
      get '/masters/search'
      expect(response).to have_http_status(:ok)

      expect(path_from_nav_help_button).to start_with(namespaced_path(@user.app_type, '/help/app_reference/'))
    end
  end
end
