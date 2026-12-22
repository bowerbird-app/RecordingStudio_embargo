# frozen_string_literal: true

require "recording_studio"
require "recording_studio_embargo/version"
require "recording_studio_embargo/copy"
require "recording_studio_embargo/errors"
require "recording_studio_embargo/configuration"
require "recording_studio_embargo/attributes"
require "recording_studio_embargo/validator"
require "recording_studio_embargo/cache"
require "recording_studio_embargo/return_to"
require "recording_studio_embargo/manage_authorization"
require "recording_studio_embargo/manage_refusal"
require "recording_studio_embargo/host_refresh"
require "recording_studio_embargo/editor"
require "recording_studio_embargo/embargo_children"
require "recording_studio_embargo/recording_extensions"
require "recording_studio_embargo/lifecycle"
require "recording_studio_embargo/notifications"
require "recording_studio_embargo/notification_notice"
require "recording_studio_embargo/services/embargoes/upsert"
require "recording_studio_embargo/services/embargoes/cancel"
require "recording_studio/capabilities/embargo"
require "recording_studio_embargo/engine"

module RecordingStudioEmbargo
  MANAGE_GATE = "embargo.manage"

  class << self
    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield(configuration) if block_given?
    end

    def reset_configuration!
      @configuration = Configuration.new
    end

    def install!
      return unless defined?(RecordingStudio)

      RecordingStudio.apply_capabilities! if RecordingStudio.respond_to?(:apply_capabilities!)
      RecordingStudio::Capabilities::Embargo.ensure_child_recordable_registered!
      Lift.install_restore_hook!
    end

    def subscribe(name, &)
      Lifecycle.subscribe(name, &)
    end

    def manage_decision(recording:, actor:, **context)
      RecordingStudio.check_gate(MANAGE_GATE, actor: actor, recording: recording, **context)
    end

    def manage_allowed?(recording:, actor:, **context)
      manage_decision(recording: recording, actor: actor, **context).allowed?
    end

    def can_manage?(recording:, actor:)
      configuration.authorize_management?(recording: recording, actor: actor) &&
        manage_allowed?(recording: recording, actor: actor)
    end

    def cache_key(...)
      Cache.key(...)
    end

    def cache_expires_in(...)
      Cache.expires_in(...)
    end

    def preload_embargo_children(recordings)
      EmbargoChildren.preload(recordings)
    end

    def embargoed?(recording)
      return false if recording.blank?
      return false unless recording.respond_to?(:embargo_active?)

      recording.embargo_active? || false
    end

    def observe_lift!(recording)
      embargo = recording&.current_embargo
      return if embargo&.lifts_at.blank?

      Lifecycle.emit_lift_if_due!(
        parent_recording_id: recording.id,
        expected_lifts_at: embargo.lifts_at
      )
    end
  end
end
