# frozen_string_literal: true

# rubocop:disable Metrics/MethodLength, Metrics/ModuleLength

module RecordingStudioEmbargo
  module NotificationNotice
    module_function

    def recipients_for(parent)
      custom = configuration.notification_recipients
      list = if custom.respond_to?(:call)
               Array(configuration.call_resolver(custom, recording: parent, parent_recording: parent))
             else
               default_recipients(parent)
             end
      list.compact
          .uniq { |recipient| [recipient.class.name, recipient.id] }
          .select { |recipient| notifiable?(recipient) }
    end

    def deliver!(type, parent, embargo)
      recipients_for(parent).each do |recipient|
        notify_recipient(type, parent, embargo, recipient)
      end
    end

    def attributes_for(type, parent, embargo, recipient)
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

    def item_name(parent)
      custom_name(parent) || recordable_name(parent) || Copy.t("notifications.fallback_item")
    end

    def notification_url(parent)
      custom_url(parent) || safe_url(explicit_path(parent)) || safe_url(explicit_path(parent.recordable)) ||
        editor_path(parent)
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

    def notify_recipient(type, parent, embargo, recipient)
      notify_without_actor(attributes_for(type, parent, embargo, recipient))
    rescue StandardError
      nil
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

    def custom_name(parent)
      custom = configuration.notification_title
      return unless custom.respond_to?(:call)

      named = configuration.call_resolver(custom, recording: parent, parent_recording: parent)
      named.to_s.strip.presence
    end

    def recordable_name(parent)
      recordable = parent.recordable
      titled = recordable.title if recordable.respond_to?(:title)
      return titled.to_s.strip if titled.present?

      named = recordable.name if recordable.respond_to?(:name)
      named.to_s.strip.presence
    end

    def formatted_lifts_at(embargo)
      zoned = embargo.lifts_at.in_time_zone(embargo.effective_zone)
      I18n.l(zoned, format: Copy.t("notice.time_format"))
    end

    def custom_url(parent)
      custom = configuration.notification_url
      return unless custom.respond_to?(:call)

      url = configuration.call_resolver(custom, recording: parent, parent_recording: parent)
      safe_url(url, allow_absolute: true)
    end

    def explicit_path(object)
      object.path if object.respond_to?(:path)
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
      return stripped if relative_path?(stripped)
      return stripped if allow_absolute && stripped.match?(%r{\Ahttps?://}i)

      nil
    end

    def relative_path?(value)
      value.start_with?("/") && !value.start_with?("//")
    end

    def idempotency_key(type, parent, lifts_at, recipient)
      ["embargo", type, parent.id, lifts_at.utc.iso8601(6), recipient.class.name, recipient.id].join("/")
    end

    def configuration
      RecordingStudioEmbargo.configuration
    end
  end
end

# rubocop:enable Metrics/MethodLength, Metrics/ModuleLength
