# frozen_string_literal: true

require "test_helper"
require "devise/test/integration_helpers"

class EmbargoAdminTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner = User.create!(
      email: "admin-owner-#{SecureRandom.hex(4)}@example.com",
      password: "Password123!",
      password_confirmation: "Password123!"
    )
    @editor = User.create!(
      email: "admin-editor-#{SecureRandom.hex(4)}@example.com",
      password: "Password123!",
      password_confirmation: "Password123!"
    )
    @stranger = User.create!(
      email: "admin-stranger-#{SecureRandom.hex(4)}@example.com",
      password: "Password123!",
      password_confirmation: "Password123!"
    )
    workspace = Workspace.create!(name: "Admin #{SecureRandom.hex(4)}")
    @root = RecordingStudio.create_root_recording!(workspace, actor: @owner)
    RecordingStudioAccessible.bootstrap_owner_access!(recording: @root, actor: @owner)
    RecordingStudioAccessible.grant_access(recording: @root, actor: @editor, role: :admin, manager_actor: @owner)
    # Seeds committed before the suite must not land in the last-30-days chart.
    RecordingStudioEmbargo::Embargo.update_all(created_at: 90.days.ago, updated_at: 90.days.ago)

    admin_recordable = AdminRoot.find_or_create_by!(name: "Admin")
    @admin_root = RecordingStudio::Recording.kept.find_by(recordable: admin_recordable)
    if @admin_root.nil?
      @admin_root = RecordingStudio.create_root_recording!(admin_recordable, actor: @owner)
      RecordingStudioAccessible.bootstrap_owner_access!(recording: @admin_root, actor: @owner)
    elsif !RecordingStudioAccessible.authorized?(actor: @owner, recording: @admin_root, role: :view)
      # db:prepare can seed this root for admin@admin.com before the suite runs.
      manager = User.find_by!(email: "admin@admin.com")
      RecordingStudioAccessible.grant_access(
        recording: @admin_root, actor: @owner, role: :admin, manager_actor: manager
      )
    end

    @active = hold("Launch notes", days_ago: 1, zone: "America/New_York", actor: @owner, state: :active)
    @lifted = hold("Press release", days_ago: 4, zone: "America/Chicago", actor: @editor, state: :lifted)
    @cancelled = hold("Questions and answers", days_ago: 8, zone: "UTC", actor: @owner, state: :cancelled)
    @older = hold("Archive note", days_ago: 40, zone: "UTC", actor: @owner, state: :active)
    Page.remove_method(:path) if Page.method_defined?(:path)
    Page.define_method(:path) { "/items/#{id}" }
  end

  teardown do
    Current.actor = nil
    Page.remove_method(:path) if Page.method_defined?(:path)
  end

  test "an admin sees the chart, the embargoes, and the release time in its zone" do
    sign_in @owner

    get recording_studio_admin.screen_path("embargoes")

    assert_response :success
    assert_select "h1", text: "Embargoes"
    assert_includes response.body, "Items under embargo until their release time."
    assert_includes response.body, "Embargoed items"

    get recording_studio_admin.screen_chart_path("embargoes")

    assert_response :success
    assert_includes response.body, "New embargoes"
    series = chart_series(response.body)
    assert_equal 1, series.length
    assert_equal "Embargoes", series.first["name"]
    assert_equal 3, series.first["data"].sum { |point| point["y"] }

    get recording_studio_admin.screen_table_path("embargoes")

    assert_response :success
    assert_includes response.body, "Launch notes"
    assert_includes response.body, %(href="/items/#{@active.recordable_id}")
    assert_includes response.body, @owner.email
    assert_includes response.body, @editor.email
    assert_includes response.body, "Active"
    assert_includes response.body, "Lifted"
    assert_includes response.body, "Cancelled"
    assert_includes response.body, release_text(@active.current_embargo)
    refute_includes response.body, "Archive note"
    assert_operator body_index("Launch notes"), :<, body_index("Press release")
    refute_includes response.body, "embargo_cancel"
    refute_includes response.body, "Delete"
  end

  test "the status filter and a wider date range change the list" do
    sign_in @owner

    get recording_studio_admin.screen_table_path("embargoes"), params: { status: "lifted" }

    assert_response :success
    assert_includes response.body, "Press release"
    refute_includes response.body, "Launch notes"
    refute_includes response.body, "Questions and answers"

    get recording_studio_admin.screen_table_path("embargoes"), params: {
      start_date: 45.days.ago.to_date.iso8601,
      end_date: Date.current.iso8601
    }

    assert_response :success
    assert_includes response.body, "Archive note"
  end

  test "a signed-in user without admin access is refused" do
    sign_in @stranger

    get recording_studio_admin.screen_path("embargoes")
    assert_response :forbidden

    get recording_studio_admin.screen_table_path("embargoes")
    assert_response :forbidden

    get recording_studio_admin.screen_chart_path("embargoes")
    assert_response :forbidden

    get recording_studio_admin.section_path("embargoes")
    assert_response :forbidden

    get recording_studio_admin.section_widget_path("embargoes", "widgets.recording_studio_embargo.recent")
    assert_response :forbidden
  end

  test "the section widget charts the last 30 days and links to the screen" do
    sign_in @owner

    get recording_studio_admin.section_path("embargoes")

    assert_response :success
    assert_includes response.body, "New embargoes"
    assert_includes response.body, "See every embargo"
    assert_includes response.body, "Embargoed items"
    assert_includes response.body, "/admin/screens/embargoes"

    get recording_studio_admin.section_widget_path("embargoes", "widgets.recording_studio_embargo.recent")

    assert_response :success
    series = chart_series(response.body)
    assert_equal 3, series.first["data"].sum { |point| point["y"] }
    assert series.first["data"].any? { |point| point["y"].zero? }
    assert_includes response.body, "/admin/screens/embargoes"
  end

  private

  def hold(title, days_ago:, zone:, actor:, state:)
    recording = @root.record(Page, actor: actor, parent_recording: @root) do |page|
      page.title = "#{title} #{SecureRandom.hex(3)}"
    end
    recording.embargo_set!(
      { enabled: true, lifts_at: 4.days.from_now, time_zone: zone, accepts_early_access_requests: false },
      actor: actor
    )
    recording.embargo_cancel!(actor: actor) if state == :cancelled

    lifts_at = state == :lifted ? 2.days.ago : 6.days.from_now
    created_at = days_ago.zero? ? Time.current : days_ago.days.ago.change(hour: 12)
    RecordingStudioEmbargo::Embargo.where(id: recording.current_embargo.id).update_all(
      lifts_at: lifts_at,
      time_zone: zone,
      created_at: created_at,
      updated_at: created_at
    )
    recording
  end

  def release_text(embargo)
    embargo.lifts_at.in_time_zone(embargo.effective_zone).strftime("%b %-d, %Y, %-l:%M %p %Z")
  end

  def chart_series(body)
    match = body.match(/data-flat-pack--chart-series-value="([^"]+)"/)
    assert match, "expected a chart series"
    JSON.parse(CGI.unescapeHTML(match[1]))
  end

  def body_index(text)
    index = response.body.index(text)
    assert index, "expected #{text}"
    index
  end
end
