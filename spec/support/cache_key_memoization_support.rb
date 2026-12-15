# frozen_string_literal: true

module CacheKeyMemoizationSupport
  # A fresh view context holds a new skeleton signature instance, unlike the process-wide
  # ApplicationController.helpers proxy.
  def fresh_master_skeleton_cache_key(user, script_name: nil)
    script_name ||= Prewarm::MasterTemplates.script_name_for(user.app_type)
    ::MasterTemplates::SkeletonSignature.new.cache_key(user_or_admin: user, paired_user: user, script_name:)
  end

  def reset_shared_helper_cache_key_memoization
    helper = ApplicationController.helpers
    # This proxy is process-wide, unlike the fresh view context used by a real request.
    helper.instance_variable_set(:@item_updates, nil)
    helper.instance_variable_set(:@partial_cache_key_access_control_timestamps, nil)
  end
end
