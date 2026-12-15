# frozen_string_literal: true

# Regression specs for GitHub Issues #1252 and #1649.
#
# PageLayoutsController#show_content renders page_layouts/_sidebar_show.erb for
# non-HTML (AJAX) requests. That partial renders help/show_embedded, which previously
# raised NameError because `library`, `section` and `subsection` are only defined as
# helper methods in HelpController. When the partial is rendered from
# PageLayoutsController those methods are absent.
#
# The link partial handles content routes directly and otherwise builds the
# regular help URL, while its existing exception handling keeps standalone
# embedded pages renderable.
#
# This spec exercises the full show_content path to ensure:
#   - No NameError is raised
#   - The embedded help wrapper div (from _show_embedded) is present in the response
#   - The response status is 200
#   - Plain UI sidebar templates render as HTML in their configured positions
#   - Content pages opened in the sidebar retain an open-in-new-tab link

require 'rails_helper'

RSpec.describe 'PageLayouts show_content embedded view', type: :request do
  include ModelSupport

  before(:each) do
    @admin, = create_admin
    @user, = create_user
    @app_type = @user.app_type

    # The user needs view_pages access to pass PageLayoutsController#show_authorized?
    # can?(:view_pages) maps to has_access_to?(:access, :general, :view_pages)
    # which resolves via the combo level :access => [:read] for :general resources.
    setup_access :view_pages, resource_type: :general, access: :read, user: @user

    # A minimal standalone page layout in the user's app type.
    # layout_name must be 'standalone' or 'view' (the :showable scope) so that
    # active_layouts (app_show_layouts) returns it for the show_content before_action.
    @page_layout = Admin::PageLayout.create!(
      layout_name: 'standalone',
      panel_name: 'regression_1252_embedded_view',
      panel_label: 'Regression 1252 Embedded View',
      app_type: @app_type,
      current_admin: @admin,
      options: "container:\n  rows:\n"
    )

    # Sign in as the regular user
    sign_out :user
    @user.confirmed_at ||= Time.now
    @user.current_admin ||= @admin
    @user.save
    get '/users/sign_in'
    sign_in @user
  end

  it 'renders without NameError and includes the help wrapper when hit via AJAX' do
    # Non-HTML Accept header triggers the non-html branch in show_content:
    #   render(partial: 'page_layouts/sidebar_show', ...)
    # which renders help/_show_embedded, which renders help/_in_new_tab_link.
    #
    # display_as=embedded makes display_embedded? return true, so _in_new_tab_link
    # enters the branch that calls `library`, `section` and `subsection`. Those are
    # helper methods defined only in HelpController. For content routes, the
    # partial uses the request path directly so the route can retain its
    # open-in-new-tab link even outside HelpController.
    #
    # master_id=0 → Master.find_with returns nil → set_page_filters returns early;
    # the render still proceeds.
    get "/content/#{@page_layout.id}/0/none",
        params: { display_as: 'embedded' },
        headers: { 'Accept' => 'text/javascript' }

    expect(response).to have_http_status(:ok)
    # The help-view-doc div comes from help/_show_embedded.html.erb and confirms
    # the partial was rendered without raising an error.
    expect(response.body).to include('help-view-doc')
  end

  it 'renders UI sidebar templates and an open-in-new-tab link for content pages' do
    @page_layout.update!(panel_name: 'page')

    below_header = '<aside id="sidebar-below-header-test">Below header</aside>'
    above_footer = <<~HTML
      <aside id="sidebar-above-footer-test">
        Above footer
        <iframe
          sandbox
          srcdoc="<h1>Hello!</h1><p>Rendered from <code>srcdoc</code>.</p>"
          src="fallback.html">
        </iframe>
      </aside>
    HTML
    [
      ['ui sidebar below header', below_header],
      ['ui sidebar above footer', above_footer]
    ].each do |name, template|
      Admin::MessageTemplate.create!(
        current_admin: @admin,
        name:,
        category: 'ui',
        message_type: :plain,
        template_type: :content,
        template:
      )
    end

    get '/content/page/library/slug',
        params: { display_as: 'embedded' },
        headers: { 'Accept' => 'text/javascript' }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(below_header)
    expect(response.body).to include(above_footer)
    expect(response.body.index(below_header)).to be < response.body.index('help-embedded-content')
    expect(response.body.index('help-embedded-content')).to be < response.body.index(above_footer)
    expect(response.body).to include('class="help-open-in-new-tab"')
    expected_content_path = namespaced_path(@user.app_type, '/content/page/library/slug')
    expect(response.body).to include("href=\"#{expected_content_path}#open-in-new-tab\"")
  end
end
