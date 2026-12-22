# frozen_string_literal: true

begin
  require "recording_studio_notifications"
rescue LoadError
  # Notifications is optional. Hosts that do not mount it skip these notices.
end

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

        register_type!(LIFTING_SOON, icon: :clock)
        register_type!(LIFTED, icon: :lock_open)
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

        deliver!(LIFTING_SOON, parent, embargo)
      end

      def deliver_lifted!(parent, expected_lifts_at)
        return unless available?
        return if parent.blank?

        embargo = parent.current_embargo
        expected = Lift.parse_time(expected_lifts_at)
        return unless embargo&.enabled? && expected && Lift.times_match?(embargo.lifts_at, expected)

        deliver!(LIFTED, parent, embargo)
      end

      def recipients_for(parent)
        custom = configuration.notification_recipients
        list = if custom.respond_to?(:call)
                 Array(configuration.call_resolver(custom, recording: parent, parent_recording: parent))
               else
                 default_recipients(parent)
               end
        list.compact.uniq { |recipient| [recipient.class.name, recipient.id] }.select { |recipient| notifiable?(recipient) }
      end

      def lead_time
        value = configuration.lift_reminder_lead_time
        return if value.nil?

        seconds = value.respond_to?(:to_f) ? value.to_f : nil
        return if seconds.nil? || seconds <= 0

        seconds
      end

      private

      def register_type!(key, icon:)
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
        return false unless embargo&.enabled? && expected && embargo.lifts_at
        return false unless Lift.times_match?(embargo.lifts_at, expected)
        return false unless Time.current < embargo.lifts_at

        reminder_at = reminder_at_for(embargo.lifts_at)
        reminder_at.present? && Time.current >= reminder_at
      end

      def reminder_at_for(lifts_at)
        lead = lead_time
        return if lead.blank? || lifts_at.blank?

        lifts_at - lead
      end

      def deliver!(type, parent, embargo)
        recipients_for(parent).each do |recipient|
          notify_recipient(type, parent, embargo, recipient)
        end
      end

      def notify_recipient(type, parent, embargo, recipient)
        notify_without_actor(notification_attributes(type, parent, embargo, recipient))
      rescue StandardError
        nil
      end

      def notification_attributes(type, parent, embargo, recipient)
        {
          notification_type: type,
          recipient: recipient,
          actor: nil,
          recording: parent,
          root_recording: parent.root_recording || parent,
          notifiable: parent.recordable,
          params: { item: item_name(parent), time: formatted_lifts_at(embargo) },
          url: notification_url(parent),
          idempotency_key: idempotency_key(type, parent, embargo.lifts_at, recipient)
        }
      end

      def notify_without_actor(attributes)
        unless defined?(Current) && Current.respond_to?(:actor) && Current.respond_to?(:actor=)
          return ::RecordingStudioNotifications.notify(**attributes)
        end

        previous = Current.actor
        Current.actor = nil
        begin
          ::RecordingStudioNotifications.notify(**attributes)
        ensure
          Current.actor = previous
        end
      end

      def default_recipients(parent)
        return [] unless defined?(RecordingStudioAccessible)
        return [] unless RecordingStudioAccessible.respond_to?(:actors_with_access)

        RecordingStudioAccessible.actors_with_access(
          recording: parent,
          minimum_role: configuration.manage_role
        ).filter_map(&:actor)
      end

      def notifiable?(recipient)
        return false if recipient.blank?
        return false unless recipient.respond_to?(:id) && recipient.id.present?
        return false if recipient.respond_to?(:persisted?) && !recipient.persisted?
        return false unless recipient.respond_to?(:email)

        recipient.email.to_s.strip.present?
      end

      def item_name(parent)
        custom = configuration.notification_title
        if custom.respond_to?(:call)
          named = configuration.call_resolver(custom, recording: parent, parent_recording: parent)
          return named.to_s.strip if named.present?
        end

        recordable = parent.recordable
        titled = recordable.title if recordable.respond_to?(:title)
        return titled.to_s.strip if titled.present?

        named = recordable.name if recordable.respond_to?(:name)
        return named.to_s.strip if named.present?

        Copy.t("notifications.fallback_item")
      end

      def formatted_lifts_at(embargo)
        zoned = embargo.lifts_at.in_time_zone(embargo.effective_zone)
        I18n.l(zoned, format: Copy.t("notice.time_format"))
      end

      def notification_url(parent)
        custom = configuration.notification_url
        if custom.respond_to?(:call)
          url = configuration.call_resolver(custom, recording: parent, parent_recording: parent)
          safe = safe_url(url, allow_absolute: true)
          return safe if safe
        end

        safe_url(explicit_path(parent)) || safe_url(explicit_path(parent.recordable)) || editor_path(parent)
      end

      def explicit_path(object)
        return unless object.respond_to?(:path)

        object.path
      end

      def editor_path(parent)
        RecordingStudioEmbargo::Engine.routes.url_helpers.edit_recording_embargo_path(parent)
      rescue StandardError
        nil
      end

      def safe_url(value, allow_absolute: false)
        return unless value.is_a?(String)

        stripped = value.strip
        return if stripped.empty? || stripped.match?(/[[:space:]]/)
        return stripped if stripped.start_with?("/") && !stripped.start_with?("//")
        return stripped if allow_absolute && stripped.match?(%r{\Ahttps?://}i)

        nil
      end

      def idempotency_key(type, parent, lifts_at, recipient)
        [
          "embargo",
          type,
          parent.id,
          lifts_at.utc.iso8601(6),
          recipient.class.name,
          recipient.id
        ].join("/")
      end

      def configuration
        RecordingStudioEmbargo.configuration
      end
    end
  end
end
