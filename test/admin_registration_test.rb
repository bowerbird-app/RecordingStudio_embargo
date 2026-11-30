# frozen_string_literal: true

require "test_helper"

class AdminRegistrationTest < Minitest::Test
  def test_registration_installs_the_screen_section_and_widget
    skip "recording_studio_admin is not installed" unless defined?(::RecordingStudioAdmin)

    assert RecordingStudioEmbargo::Admin.register!
    assert_equal "2.23.0", RecordingStudioEmbargo::Admin::MINIMUM_VERSION

    screen = RecordingStudioAdmin.screen_for("embargoes")
    section = RecordingStudioAdmin.section_for("embargoes")
    widget = RecordingStudioAdmin.widget_for("widgets.recording_studio_embargo.recent")

    assert_equal "Embargoes", screen.title
    assert_equal "Embargoes", section.title
    assert_equal :chart, widget.type
    assert_equal "New embargoes", widget.title.call(nil)
    assert_equal "widgets.recording_studio_embargo.recent", widget.key
  end

  def test_an_older_admin_is_refused
    skip "recording_studio_admin is not installed" unless defined?(::RecordingStudioAdmin)

    replace_version("2.22.0") do
      error = assert_raises(RecordingStudioEmbargo::ConfigurationError) do
        RecordingStudioEmbargo::Admin.ensure_supported_version!
      end

      assert_includes error.message, "2.23.0"
    end
  end

  private

  def replace_version(version)
    previous = RecordingStudioAdmin.send(:remove_const, :VERSION)
    RecordingStudioAdmin.const_set(:VERSION, version)
    yield
  ensure
    RecordingStudioAdmin.send(:remove_const, :VERSION) if RecordingStudioAdmin.const_defined?(:VERSION, false)
    RecordingStudioAdmin.const_set(:VERSION, previous) if previous
  end
end
