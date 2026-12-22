# frozen_string_literal: true

module RecordingStudioEmbargo
  class Configuration
    attr_accessor :default_time_zone, :manage_role, :broadcast_page_refresh,
                  :current_actor_resolver, :management_authorizer,
                  :lift_reminder_lead_time, :notification_recipients,
                  :notification_url, :notification_title
    attr_reader :hooks, :layout

    def initialize
      assign_defaults
      @hooks = RecordingStudio::Hooks.new
    end

    def layout=(value)
      @layout = RecordingStudio::Layout.accept(value)
    end

    def to_h
      {
        default_time_zone: default_time_zone,
        layout: layout,
        manage_role: manage_role,
        broadcast_page_refresh: broadcast_page_refresh,
        lift_reminder_lead_time: lift_reminder_lead_time,
        hooks_registered: hooks.instance_variable_get(:@registry).transform_values(&:size)
      }
    end

    def merge!(hash)
      return unless hash.respond_to?(:each)

      hash.each do |key, value|
        setter = "#{key}="
        public_send(setter, value) if respond_to?(setter)
      end
    end

    def actor_for(controller: nil)
      call_resolver(current_actor_resolver, controller: controller)
    end

    def authorize_management?(recording:, actor:, controller: nil)
      call_resolver(management_authorizer, recording: recording, actor: actor, controller: controller)
    end

    def call_resolver(resolver, **arguments)
      return resolver unless resolver.respond_to?(:call)

      resolver.call(**accepted_arguments(resolver, arguments))
    rescue StandardError
      false
    end

    private

    def assign_defaults
      @default_time_zone = default_rails_time_zone
      @layout = nil
      @manage_role = :edit
      @broadcast_page_refresh = true
      @lift_reminder_lead_time = 24.hours
      @notification_recipients = nil
      @notification_url = nil
      @notification_title = nil
      @current_actor_resolver = method(:default_actor)
      @management_authorizer = method(:default_management_authorizer)
    end

    def default_rails_time_zone
      return Time.zone.name if Time.zone

      "UTC"
    rescue StandardError
      "UTC"
    end

    def default_actor(controller: nil)
      from_controller = controller&.try(:current_user)
      return from_controller if from_controller.present?
      return Current.actor if defined?(Current) && Current.respond_to?(:actor)

      nil
    end

    def default_management_authorizer(recording:, actor:, controller: nil)
      actor ||= actor_for(controller: controller)
      return false if actor.blank? || recording.blank?
      return false unless defined?(RecordingStudioAccessible)

      RecordingStudioAccessible.authorized?(
        actor: actor,
        recording: recording,
        role: manage_role.to_sym
      )
    rescue StandardError
      false
    end

    def accepted_arguments(resolver, arguments)
      parameters = resolver.respond_to?(:parameters) ? resolver.parameters : []
      return arguments if parameters.any? { |type, _name| type == :keyrest }

      supported = parameters.filter_map { |type, name| name if %i[key keyreq].include?(type) }
      arguments.slice(*supported)
    end
  end
end
