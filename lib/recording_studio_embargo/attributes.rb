# frozen_string_literal: true

module RecordingStudioEmbargo
  class Attributes
    KEYS = %i[enabled lifts_at time_zone accepts_early_access_requests].freeze
    TIME_ZONE_ALIASES = { "manila" => "Asia/Manila" }.freeze

    def self.parse(parent_recording:, raw:)
      new(parent_recording, raw).parse
    end

    def self.canonical_time_zone(value)
      return value if value.blank?

      text = value.to_s.strip
      TIME_ZONE_ALIASES.fetch(text.downcase, text)
    end

    def self.zone_for(value)
      ActiveSupport::TimeZone[canonical_time_zone(value)] || ActiveSupport::TimeZone["UTC"]
    end

    def self.calendar_date?(value)
      parts = Date._parse(value.to_s)
      %i[year mon mday].all? { |key| parts.key?(key) }
    end

    def initialize(parent_recording, raw)
      @parent_recording = parent_recording
      @raw = hashify(raw).symbolize_keys
    end

    def parse
      current = parent_recording.respond_to?(:current_embargo) ? parent_recording.current_embargo : nil
      merged = preserved(current)
      assign_provided(merged)
      merged[:lifts_at] = coerce_time(merged[:lifts_at], merged[:time_zone])
      merged
    end

    private

    attr_reader :parent_recording, :raw

    def preserved(current)
      {
        enabled: current&.enabled || false,
        lifts_at: current&.lifts_at,
        time_zone: current&.time_zone.presence || RecordingStudioEmbargo.configuration.default_time_zone,
        accepts_early_access_requests: current&.accepts_early_access_requests? || false
      }
    end

    def assign_provided(merged)
      assign_enabled(merged)
      assign_time_zone(merged)
      assign_accepts_early_access_requests(merged)
      merged[:lifts_at] = raw[:lifts_at] if raw.key?(:lifts_at)
    end

    def assign_enabled(merged)
      merged[:enabled] = boolean_cast(raw[:enabled]) if raw.key?(:enabled)
    end

    def assign_time_zone(merged)
      return unless raw.key?(:time_zone)

      merged[:time_zone] = self.class.canonical_time_zone(raw[:time_zone]).presence || merged[:time_zone]
    end

    def assign_accepts_early_access_requests(merged)
      return unless raw.key?(:accepts_early_access_requests)

      merged[:accepts_early_access_requests] = boolean_cast(raw[:accepts_early_access_requests])
    end

    def coerce_time(value, time_zone)
      return if value.blank?
      return value.utc if value.respond_to?(:utc) && !value.is_a?(String)

      parse_time(value, time_zone)
    end

    def parse_time(value, time_zone)
      return if value.blank?

      text = value.to_s
      raise Invalid, Copy.t("errors.lifts_at_invalid") unless self.class.calendar_date?(text)

      zone = self.class.zone_for(time_zone)
      parsed = zone_parse(text, zone)
      raise Invalid, Copy.t("errors.lifts_at_invalid") if parsed.blank? || shifted_wall_time?(parsed, value, zone)

      parsed.utc
    end

    def zone_parse(text, zone)
      zone.parse(text)
    rescue ArgumentError
      raise Invalid, Copy.t("errors.lifts_at_invalid")
    end

    def shifted_wall_time?(parsed, value, zone)
      text = value.to_s
      return false if Date._parse(text).key?(:offset)

      date = text[/\d{4}-\d{2}-\d{2}/]
      clock = text[/(\d{2}:\d{2})/, 1]
      return false if date.blank? || clock.blank?

      local = parsed.in_time_zone(zone)
      local.strftime("%Y-%m-%d") != date || local.strftime("%H:%M") != clock
    end

    def boolean_cast(value) # rubocop:disable Naming/PredicateMethod
      false_values = [false, nil, "", 0, "0", "false", "FALSE", "off", "f"]
      return false if false_values.include?(value)

      true
    end

    def hashify(value)
      return {} if value.blank?
      return value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
      return value.to_h if value.respond_to?(:to_h)

      {}
    rescue StandardError
      {}
    end
  end
end
