# frozen_string_literal: true

class AppVersionController < ApplicationController
  before_action :authenticate_user_or_admin!

  # Render the application version without resolving an app-type namespace.
  # @return [void]
  def show
    render json: { version: Application.version }
  end
end
