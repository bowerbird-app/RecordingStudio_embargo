# frozen_string_literal: true

module RecordingStudioEmbargo
  class Embargo < ApplicationRecord
    self.table_name = "recording_studio_embargo_embargoes"

    if respond_to?(:recording_studio_recordable)
      recording_studio_recordable label: "Embargo", plural_label: "Embargoes", root: false
    end

    validates :time_zone, presence: true
    validate :time_zone_is_known
    validate :lifts_at_is_usable

    def active?(at = Time.current)
      enabled? && lifts_at.present? && lifts_at > at
    end

    def apply_configuration!(attrs)
      self.enabled = attrs.fetch(:enabled)
      self.lifts_at = attrs[:lifts_at]
      self.time_zone = Attributes.canonical_time_zone(attrs[:time_zone]).presence || "UTC"
      self.accepts_early_access_requests = attrs[:accepts_early_access_requests] ? true : false
    end

    def effective_zone
      Attributes.zone_for(time_zone)
    end

    private

    def time_zone_is_known
      return if time_zone.blank?
      return if ActiveSupport::TimeZone[Attributes.canonical_time_zone(time_zone)]

      errors.add(:time_zone, Copy.t("errors.time_zone_invalid"))
    end

    def lifts_at_is_usable
      return unless enabled?

      message = lifts_at_error
      errors.add(:lifts_at, message) if message
    end

    def lifts_at_error
      return Copy.t("errors.lifts_at_invalid") if unusable_lifts_at_text?
      return Copy.t("errors.lifts_at_required") if lifts_at.blank?
      return Copy.t("errors.lifts_at_future") unless lifts_at > Time.current

      nil
    end

    def unusable_lifts_at_text?
      raw = lifts_at_before_type_cast
      raw.is_a?(String) && raw.present? && !Attributes.calendar_date?(raw)
    end
  end
end
