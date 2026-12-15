# frozen_string_literal: true

require 'rails_helper'

# Guards JavaScript navigation and request code against adding new app-scoped
# absolute paths that bypass the per-request app namespace helper.
RSpec.describe 'JavaScript app namespace paths' do
  let(:app_scoped_path) do
    %r{(['"`])/(?:masters|reports|nfs_store|activity_log|definitions|pages|help|content|redcap|external_identifiers)(?:/|[?.#'`"])}
  end

  it 'routes app-scoped absolute URL literals through app_path' do
    javascript_root = Rails.root.join('app/assets/javascripts/app')
    violations = []

    Dir.glob(javascript_root.join('**/*.js')).each do |file_path|
      relative_path = Pathname.new(file_path).relative_path_from(javascript_root).to_s
      next if relative_path == '_fpa_app_paths.js'

      File.foreach(file_path).with_index(1) do |line, line_number|
        next unless line.match?(app_scoped_path)
        next if line.include?('_fpa.app_path(') || line.include?('_fpa.app_relative_path(')
        next if line.include?('indexOf(') || line.include?('.replace(')
        next if relative_path == '_fpa_loaded.js' && line.include?("'/pages/home?use_app_type='")

        violations << "#{relative_path}:#{line_number}: #{line.strip}"
      end
    end

    expect(violations).to be_empty, "Unprefixed app-scoped paths found:\n#{violations.join("\n")}"
  end
end
