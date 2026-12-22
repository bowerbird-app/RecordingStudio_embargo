# frozen_string_literal: true

require "active_job"

module RecordingStudioEmbargo
  class LiftReminderJob < ActiveJob::Base
    queue_as :default

    def perform(parent_recording_id, expected_lifts_at)
      Notifications.deliver_reminder!(
        parent_recording_id: parent_recording_id,
        expected_lifts_at: expected_lifts_at
      )
    end
  end
end
