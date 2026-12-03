# frozen_string_literal: true

module Redcap
  #
  # Display of REDCap project admin records in the admin index and details
  module ProjectAdminsHelper
    StatusBadgeClasses = {
      'label-danger' => %i[request_failed scheduled_run_failed manual_run_failed api_password_invalid
                           api_password_blank invalid_metadata],
      'label-warning' => %i[scheduled_run_completed_with_errors manual_run_completed_with_errors changes_detected],
      'label-success' => %i[scheduled_run_successful manual_run_successful schedule_run_set_configured
                            records_unchanged_since_last_pull],
      'label-info' => %i[records_request_job_set_up retrieving_records validating_records storing_records
                         checking_deleted_records],
      'label-default' => %i[stopped_manually]
    }.each_with_object({}) do |(css_class, keys), map|
      keys.each { |key| map[Redcap::ProjectAdmin::Statuses[key]] = css_class }
    end.freeze

    #
    # The status to display for a project. A problem with the stored API password is shown
    # in place of the stored status, unless the project is disabled.
    # @return [String | nil]
    def project_admin_display_status(project_admin)
      problem = project_admin.api_password_problem unless project_admin.disabled?
      problem ? Redcap::ProjectAdmin::Statuses[problem] : project_admin.status
    end

    #
    # The status shown in the admin index as a colour coded badge. Not shown when transfer mode is 'none'.
    # @return [ActiveSupport::SafeBuffer | nil]
    def project_admin_index_status(project_admin)
      return if project_admin.transfer_mode_none?

      status = project_admin_display_status(project_admin)
      content_tag(:span, status, class: ['label', project_admin_status_badge_class(status)]) if status
    end

    #
    # The frequency shown in the admin index. Not shown when transfer mode is 'none'.
    # @return [String | nil]
    def project_admin_index_frequency(project_admin)
      project_admin.frequency unless project_admin.transfer_mode_none?
    end

    #
    # Bootstrap label class for a colour coded status badge
    # @return [String]
    def project_admin_status_badge_class(status)
      StatusBadgeClasses.fetch(status, 'label-default')
    end
  end
end
