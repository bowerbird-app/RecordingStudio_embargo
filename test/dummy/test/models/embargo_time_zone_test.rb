# frozen_string_literal: true

require "test_helper"

class EmbargoTimeZoneTest < ActiveSupport::TestCase
  setup do
    @owner = User.create!(
      email: "tz-owner-#{SecureRandom.hex(4)}@example.com",
      password: "Password123!",
      password_confirmation: "Password123!"
    )
    workspace = Workspace.create!(name: "TZ #{SecureRandom.hex(4)}")
    @root = RecordingStudio.create_root_recording!(workspace, actor: @owner)
    @page = @root.record(Page, actor: @owner, parent_recording: @root) do |page|
      page.title = "TZ page #{SecureRandom.hex(4)}"
    end
    RecordingStudioAccessible.bootstrap_owner_access!(recording: @root, actor: @owner)
  end

  teardown do
    Current.actor = nil
  end

  test "Manila aliases are stored and resolved as Asia/Manila" do
    ["Manila", "manila", " MANILA "].each do |name|
      @page.embargo_set!(
        {
          enabled: true,
          lifts_at: 3.days.from_now,
          time_zone: name,
          accepts_early_access_requests: false
        },
        actor: @owner
      )

      embargo = @page.reload.current_embargo
      assert_equal "Asia/Manila", embargo.time_zone, name.inspect
      assert_equal "Asia/Manila", embargo.effective_zone.tzinfo.identifier, name.inspect
    end
  end

  test "an unknown time zone is rejected" do
    error = assert_raises(RecordingStudioEmbargo::Invalid) do
      @page.embargo_set!(
        {
          enabled: true,
          lifts_at: 3.days.from_now,
          time_zone: "NotAPlace",
          accepts_early_access_requests: false
        },
        actor: @owner
      )
    end

    assert_includes error.message, "known time zone"
  end

  test "apply_configuration stores Manila as Asia/Manila and rejects unknown zones" do
    embargo = RecordingStudioEmbargo::Embargo.new(
      enabled: false,
      accepts_early_access_requests: false
    )
    embargo.apply_configuration!(
      enabled: false,
      lifts_at: nil,
      time_zone: "manila",
      accepts_early_access_requests: false
    )

    assert embargo.valid?
    assert_equal "Asia/Manila", embargo.time_zone
    assert_equal "Asia/Manila", embargo.effective_zone.tzinfo.identifier

    embargo.apply_configuration!(
      enabled: false,
      lifts_at: nil,
      time_zone: "NotAPlace",
      accepts_early_access_requests: false
    )

    refute embargo.valid?
    assert_includes embargo.errors[:time_zone].join, "known time zone"
  end
end
