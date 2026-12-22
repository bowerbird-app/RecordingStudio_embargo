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
    active = RecordingStudioAdmin.widget_for("widgets.recording_studio_embargo.active")
    lifted = RecordingStudioAdmin.widget_for("widgets.recording_studio_embargo.lifted")
    cancelled = RecordingStudioAdmin.widget_for("widgets.recording_studio_embargo.cancelled")

    assert_equal "Embargoes", screen.title
    assert_equal "Embargoes", section.title
    assert_equal(
      %w[
        widgets.recording_studio_embargo.active
        widgets.recording_studio_embargo.lifted
        widgets.recording_studio_embargo.cancelled
        widgets.recording_studio_embargo.recent
      ],
      section.widget_keys
    )
    assert_equal :chart, widget.type
    assert_equal "Embargoes over time", widget.title.call(nil)
    assert_equal "widgets.recording_studio_embargo.recent", widget.key
    assert_equal :number, active.type
    assert_equal :number, lifted.type
    assert_equal :number, cancelled.type
    assert_equal "Active embargoes", active.title.call(nil)
    assert_equal "Lifted", lifted.title.call(nil)
    assert_equal "Cancelled", cancelled.title.call(nil)
  end

  def test_admin_stays_optional
    source = File.read(File.expand_path("../lib/recording_studio_embargo/admin.rb", __dir__))
    gemspec = File.read(File.expand_path("../recording_studio_embargo.gemspec", __dir__))

    assert_includes source, "rescue LoadError"
    refute_includes gemspec, 'spec.add_dependency "recording_studio_admin"'
    assert RecordingStudioEmbargo::Admin.available?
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
