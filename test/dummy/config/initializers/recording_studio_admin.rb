# frozen_string_literal: true

RecordingStudioAdmin.configure do |config|
  config.authentication_method = :authenticate_user!
  config.current_actor_method = :current_user
  config.access_recording_resolver = lambda { |_context|
    RecordingStudioAccessible.admin_root
  }
  # Root Switchable's current workspace must not replace the admin root.
  # The two recordings have to match or Admin refuses the request.
  config.current_root_recording_resolver = lambda { |_context|
    RecordingStudioAccessible.admin_root
  }
  # Draw the section chart in the first response so the page is not a skeleton.
  config.async_widgets.enabled = false
end
