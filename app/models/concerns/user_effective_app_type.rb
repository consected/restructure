# frozen_string_literal: true

# Keeps request and temporary app-type context separate from a user's persisted preference.
module UserEffectiveAppType
  extend ActiveSupport::Concern

  included do
    before_save :log_app_type_change
  end

  # @return [Integer, nil] the temporary app-type ID, when an effective value is set
  attr_reader :effective_app_type_id

  # Set the app type used by the current request or temporary in-process operation.
  # @param id [Admin::AppType, Integer, nil] app type or ID to use without persisting it
  # @return [Object, nil] the result of clearing cached associations when the value changes
  def effective_app_type_id=(id)
    id = id.id if id.is_a?(Admin::AppType)
    previous_app_type_id = app_type_id
    @effective_app_type_id_set = true
    @effective_app_type_id = id
    @effective_app_type = nil
    clear_assoc_cache if previous_app_type_id != id
  end

  # Temporarily use an app type and restore the exact prior context after the block.
  # @param app_type_or_id [Admin::AppType, Integer] app type to use in the block
  # @yield block executed with the temporary app type context
  # @return [Object] the value returned by the block
  def with_app_type(app_type_or_id)
    previous_effective_app_type_set = @effective_app_type_id_set
    previous_effective_app_type_id = @effective_app_type_id
    previous_effective_app_type = @effective_app_type

    self.effective_app_type_id = app_type_or_id
    yield
  ensure
    current_app_type_id = app_type_id
    @effective_app_type_id_set = previous_effective_app_type_set
    @effective_app_type_id = previous_effective_app_type_id
    @effective_app_type = previous_effective_app_type
    clear_assoc_cache if current_app_type_id != app_type_id
  end

  # Read the effective app type ID, falling back to the persisted Active Record attribute.
  # @return [Integer, nil] the effective or persisted app type ID
  def app_type_id
    return effective_app_type_id if @effective_app_type_id_set

    super
  end

  # Read the effective app-type association, falling back to Active Record when unset.
  # @return [Admin::AppType, nil] the effective or persisted app type
  def app_type
    return super unless @effective_app_type_id_set
    return if effective_app_type_id.nil?
    return @effective_app_type if @effective_app_type&.id == effective_app_type_id

    @effective_app_type = Admin::AppType.find_by(id: effective_app_type_id)
  end

  # Explicitly persist a user-selected app type and clear temporary request context.
  # Incidental Devise and tracking saves therefore cannot change the profile preference.
  # @param id [Admin::AppType, Integer, nil] app type or ID to save as the user's preference
  # @return [true] when the user is successfully saved
  # @raise [ActiveRecord::RecordInvalid] if the user cannot be saved
  def persist_app_type!(id)
    clear_effective_app_type
    self.app_type_id = id.is_a?(Admin::AppType) ? id.id : id
    association(:app_type).reset
    save!
  end

  private

  # Clear temporary app-type state and restore association scopes to the stored value.
  # @return [Object, nil] the result of clearing cached associations when the value changes
  def clear_effective_app_type
    return unless @effective_app_type_id_set

    previous_app_type_id = @effective_app_type_id
    @effective_app_type_id_set = false
    @effective_app_type_id = nil
    @effective_app_type = nil
    clear_assoc_cache if previous_app_type_id != self[:app_type_id]
  end

  # Log an actual persisted app-type change when diagnostic logging is enabled.
  # @return [Object, nil] the logger result, or nil when no change should be logged
  # @note This callback has the side effect of writing the old and new IDs and caller frames to the Rails log.
  #       Its extracted implementation frame retains the original User model log path for compatibility.
  def log_app_type_change
    return unless Settings::LogUserAppTypeChanges && persisted? && will_save_change_to_app_type_id?

    caller_frames = caller_locations.filter_map do |location|
      next unless location.path.include?('/app/')

      source_path = location.path.sub(
        %r{/models/concerns/user_effective_app_type\.rb\z}, '/models/user.rb'
      )
      "#{source_path}:#{location.lineno}"
    end.first(5)
    Rails.logger.info(
      "Persisted app_type_id change user_id=#{id} old=#{attribute_in_database('app_type_id')} " \
      "new=#{self[:app_type_id]} caller=#{caller_frames.join(' | ')}"
    )
  end
end
