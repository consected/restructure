# frozen_string_literal: true

# Display configuration information related to the server, to assist in fault finding
# and ensuring correct deployment
class Admin::ServerInfoController < AdminController
  def index
    @server_info = si = Admin::ServerInfo.new(current_admin)

    @app_settings = si.app_settings
    @nfs_store_settings = si.nfs_store_settings
    @db_settings = si.db_settings
    @db_version = si.db_version
    @memcached_stats = si.memcached_stats
    @passenger_stats = si.passenger_status
    @passenger_memory_stats = si.passenger_memory_stats
    @processes = si.processes
    @delayed_job_summary = si.delayed_job_summary
    @disk_usage = si.disk_usage
    @instance_id = si.instance_id
    @nfs_source_filesystem_status = si.nfs_source_filesystem_status
    @nfs_store_mount_dirs = si.nfs_store_mount_dirs
    @configuration_successful = si.configuration_successful
    @configuration_failed_reason = si.configuration_failed_reason
    render 'admin/server_info/index'
  end

  def rails_log
    si = Admin::ServerInfo.new(current_admin)
    @search = params[:search]
    @search = DateTime.now.iso8601[0..14].sub('T', '.') if @search.blank?
    @exclude = params[:exclude]
    @trailing_context = params[:trailing_context]
    @trailing_context = 20 if params[:trailing_context].blank?
    # Make sure the regex is valid
    Regexp.new(@search)
    Regexp.new(@exclude) unless @exclude.blank?

    @rails_log = si.rails_log(@search, exclude: @exclude, trailing_context: @trailing_context)
    render 'admin/server_info/rails_log'
  end
end
