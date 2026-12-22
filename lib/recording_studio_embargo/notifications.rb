# frozen_string_literal: true

# rubocop:disable Metrics/MethodLength, Naming/PredicateMethod

begin
  require "recording_studio_notifications"
rescue LoadError
  # Notifications is optional. Hosts that do not mount it skip these notices.
end

require_relative "lift_reminder_job"
require_relative "notification_notice"

module RecordingStudioEmbargo
  # Soft registration for Recording Studio Notifications. Types and delivery
  # load only when that gem is present.
  module Notifications
    LIFTING_SOON = :embargo_lifting_soon
    LIFTED = :embargo_lifted
    KEY_PREFIX = "recording_studio_embargo.notifications"
    PARAMS = %i[item time].freeze
    SAMPLE_PARAMS = { item: "Spring film", time: "12 Mar 2026, 9:00 AM AEDT" }.freeze

    class << self
      def available?
        defined?(::RecordingStudioNotifications) &&
          ::RecordingStudioNotifications.respond_to?(:notify) &&
          ::RecordingStudioNotifications.respond_to?(:notification_types)
      end

      def register!
        return false unless available?

        register_type(LIFTING_SOON, icon: :clock)
        register_type(LIFTED, icon: :lock_open)
        true
      end

      def enqueue_reminder(parent, current)
        return unless available?
        return if current.blank? || current.lifts_at.blank?
        return unless defined?(ActiveJob::Base)

        reminder_at = reminder_at_for(current.lifts_at)
        return if reminder_at.blank? || !reminder_at.future?

        LiftReminderJob.set(wait_until: reminder_at).perform_later(parent.id.to_s, current.lifts_at.iso8601(6))
      end

      def deliver_reminder!(parent_recording_id:, expected_lifts_at:)
        return unless available?

        parent = RecordingStudio::Recording.find_by(id: parent_recording_id)
        return if parent.blank?

        embargo = parent.current_embargo
        expected = Lift.parse_time(expected_lifts_at)
        return unless reminder_current?(embargo, expected)

        NotificationNotice.deliver!(LIFTING_SOON, parent, embargo)
      end

      def deliver_lifted!(parent, expected_lifts_at)
        return unless available?
        return if parent.blank?

        embargo = parent.current_embargo
        expected = Lift.parse_time(expected_lifts_at)
        return unless current_lift?(embargo, expected)

        NotificationNotice.deliver!(LIFTED, parent, embargo)
      end

      def recipients_for(parent)
        NotificationNotice.recipients_for(parent)
      end

      def lead_time
        value = configuration.lift_reminder_lead_time
        return if value.nil?

        seconds = value.respond_to?(:to_f) ? value.to_f : nil
        return if seconds.nil? || seconds <= 0

        seconds
      end

      private

      def register_type(key, icon:)
        types = ::RecordingStudioNotifications.notification_types
        return if types.registered?(key)

        types.register(key, **type_options(key, icon))
      end

      def type_options(key, icon)
        prefix = "#{KEY_PREFIX}.#{key}"
        {
          label_key: "#{prefix}.label",
          description_key: "#{prefix}.description",
          title_key: "#{prefix}.title",
          body_key: "#{prefix}.body",
          trigger_key: "#{prefix}.trigger",
          params: PARAMS,
          sample_params: SAMPLE_PARAMS,
          category: :activity,
          icon: icon,
          default_channels: [:in_app],
          available_channels: %i[in_app email],
          allowed_cadences: [:individual],
          default_cadence: :individual,
          scope: :root
        }
      end

      def reminder_current?(embargo, expected)
        return false unless current_lift?(embargo, expected)
        return false unless Time.current < embargo.lifts_at

        reminder_at = reminder_at_for(embargo.lifts_at)
        reminder_at.present? && Time.current >= reminder_at
      end

      def current_lift?(embargo, expected)
        embargo&.enabled? && expected && embargo.lifts_at && Lift.times_match?(embargo.lifts_at, expected)
      end

      def reminder_at_for(lifts_at)
        lead = lead_time
        return if lead.blank? || lifts_at.blank?

        lifts_at - lead
      end

      def configuration
        RecordingStudioEmbargo.configuration
      end
    end
  end
end

# rubocop:enable Metrics/MethodLength, Naming/PredicateMethod
