# frozen_string_literal: true

require "test_helper"
require "devise/test/integration_helpers"
require "active_job/test_helper"

class EmbargoManageGateTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  setup do
    RecordingStudio::Gates.reset!
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @owner = create_user("gate-owner")
    @stranger = create_user("gate-stranger")
    workspace = Workspace.create!(name: "Gate #{SecureRandom.hex(4)}")
    @root = RecordingStudio.create_root_recording!(workspace, actor: @owner)
    @page = @root.record(Page, actor: @owner, parent_recording: @root) do |page|
      page.title = "Gate page #{SecureRandom.hex(4)}"
    end
    RecordingStudioAccessible.bootstrap_owner_access!(recording: @root, actor: @owner)
    @lifts_at = 2.days.from_now.change(usec: 0)
    @page.embargo_set!(
      {
        enabled: true,
        lifts_at: @lifts_at,
        time_zone: "America/New_York",
        accepts_early_access_requests: true
      },
      actor: @owner
    )
  end

  teardown do
    RecordingStudio::Gates.reset!
    ActiveJob::Base.queue_adapter = @previous_adapter
    Current.actor = nil
  end

  test "a gate with no checks allows edit and update" do
    sign_in @owner

    get edit_path

    assert_response :success
    assert_select "#embargo-form"
    assert RecordingStudioEmbargo.manage_allowed?(recording: @page, actor: @owner)

    patch update_path, params: embargo_params(time_zone: "America/Chicago")

    assert_redirected_to edit_path
    assert_equal "America/Chicago", @page.reload.current_embargo.time_zone
  end

  test "a denying check blocks edit, update, upsert, and cancel" do
    register_check { false }
    sign_in @owner

    get edit_path
    assert_response :forbidden
    refute_includes response.body, "embargo-form"

    patch update_path, params: embargo_params(time_zone: "America/Chicago")
    assert_response :forbidden
    assert_equal "America/New_York", @page.reload.current_embargo.time_zone

    error = assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_set!({ lifts_at: 5.days.from_now }, actor: @owner)
    end
    assert_includes error.message, "not allowed"
    refute_kind_of RecordingStudio::Denial, error
    assert_equal @lifts_at, @page.reload.current_embargo.lifts_at

    error = assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_cancel!(actor: @owner)
    end
    assert_includes error.message, "not allowed"
    refute_kind_of RecordingStudio::Denial, error
    assert @page.reload.embargo_active?
    refute @page.embargo_child_recording.events.exists?(action: "embargo_cancelled")
  end

  test "a redirecting gate renders inside a turbo frame and still redirects a full page" do
    register_check do
      RecordingStudio::GateDecision.deny(
        redirect_to: "/docs/install",
        details: {
          title: "Subscription is required",
          subtitle: "An embargo needs a subscription.",
          button: "See plans"
        }
      )
    end
    sign_in @owner

    get edit_path

    assert_redirected_to "/docs/install"
    refute_includes response.body, "Subscription is required"

    get edit_path, headers: frame_headers

    assert_response :success
    assert_equal "text/html", response.media_type
    assert_nil response.headers["Location"]
    assert_select "turbo-frame#pk-editor-xl-screen h3", text: "Subscription is required"
    assert_includes response.body, "An embargo needs a subscription."
    assert_select "a[data-turbo-frame='_top'][href='/docs/install']", text: "See plans"
    refute_includes response.body, "embargo-form"
    refute_includes response.body, "<html"

    patch update_path, params: embargo_params(time_zone: "America/Chicago"), headers: frame_headers

    assert_response :success
    assert_select "turbo-frame#pk-editor-xl-screen h3", text: "Subscription is required"
    assert_equal "America/New_York", @page.reload.current_embargo.time_zone

    patch update_path, params: embargo_params(time_zone: "America/Chicago")

    assert_redirected_to "/docs/install"
    assert_equal "America/New_York", @page.reload.current_embargo.time_zone
  end

  test "a turbo frame with no panel words uses the recording studio denial" do
    register_check { RecordingStudio::GateDecision.deny(redirect_to: "/docs/install") }
    sign_in @owner

    get edit_path, headers: frame_headers

    assert_response :success
    assert_select "turbo-frame#pk-editor-xl-screen h3", text: "You can't open this yet"
    assert_select "turbo-frame#pk-editor-xl-screen p", text: "Your account doesn't include this."
    assert_select "a[data-turbo-frame='_top'][href='/docs/install']", text: "See options"
    refute_includes response.body, "embargo-form"
  end

  test "a turbo frame page display reloads the visit instead of filling the frame" do
    register_check do
      RecordingStudio::GateDecision.deny(
        redirect_to: "/docs/install",
        details: { display: :page }
      )
    end
    sign_in @owner

    get edit_path, headers: frame_headers

    assert_response :success
    assert_select "meta[name='turbo-visit-control'][content='reload']"
    refute_includes response.body, "pk-editor-xl-screen"
    refute_includes response.body, "embargo-form"
  end

  test "a top turbo frame still redirects" do
    register_check { RecordingStudio::GateDecision.deny(redirect_to: "/docs/install") }
    sign_in @owner

    get edit_path, headers: frame_headers("_top")

    assert_redirected_to "/docs/install"
  end

  test "a turbo frame without a redirect location stays forbidden" do
    register_check { false }
    sign_in @owner

    get edit_path, headers: frame_headers

    assert_response :forbidden
    refute_includes response.body, "You can't open this yet"
    refute_includes response.body, "embargo-form"

    patch update_path, params: embargo_params(time_zone: "America/Chicago"), headers: frame_headers

    assert_response :forbidden
    assert_equal "America/New_York", @page.reload.current_embargo.time_zone

    get recording_studio_embargo.edit_recording_embargo_path("missing"), headers: frame_headers

    assert_response :not_found
  end

  test "a turbo frame without the manage role stays forbidden" do
    register_check do
      RecordingStudio::GateDecision.deny(
        redirect_to: "/docs/install",
        details: { title: "Subscription is required" }
      )
    end
    sign_in @stranger

    get edit_path, headers: frame_headers

    assert_response :forbidden
    refute_includes response.body, "Subscription is required"

    patch update_path, params: embargo_params(time_zone: "America/Chicago"), headers: frame_headers

    assert_response :forbidden
    assert_equal "America/New_York", @page.reload.current_embargo.time_zone
  end

  test "a same-origin redirect is followed and an off-site redirect is refused" do
    register_check { RecordingStudio::GateDecision.deny(redirect_to: "/docs/install") }
    sign_in @owner

    get edit_path
    assert_redirected_to "/docs/install"

    patch update_path, params: embargo_params(time_zone: "America/Chicago")
    assert_redirected_to "/docs/install"
    assert_equal "America/New_York", @page.reload.current_embargo.time_zone

    RecordingStudio::Gates.reset!
    register_check { RecordingStudio::GateDecision.deny(redirect_to: "https://evil.test/plans") }

    get edit_path
    assert_response :forbidden
    assert_nil response.headers["Location"]

    get edit_path, headers: frame_headers
    assert_response :forbidden
    assert_nil response.headers["Location"]
    refute_includes response.body, "You can't open this yet"

    patch update_path, params: embargo_params(time_zone: "America/Chicago")
    assert_response :forbidden
    assert_nil response.headers["Location"]
    assert_equal "America/New_York", @page.reload.current_embargo.time_zone
  end

  test "a check that raises denies the editor and the save" do
    register_check { raise "plan lookup failed" }
    sign_in @owner

    get edit_path
    assert_response :forbidden

    assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_set!({ lifts_at: 5.days.from_now }, actor: @owner)
    end
    assert_equal @lifts_at, @page.reload.current_embargo.lifts_at
    assert @page.current_embargo.active?
  end

  test "a paywall gate deny raises a billing Denial on set and cancel" do
    register_check do
      RecordingStudio::GateDecision.deny(
        redirect_to: "/plans",
        code: :paywall_locked,
        details: { message: "Embargoes are on a paid plan.", feature: "embargo" }
      )
    end

    error = assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_set!({ lifts_at: 5.days.from_now }, actor: @owner)
    end
    assert_kind_of RecordingStudio::Denial, error
    assert_equal :paywall_locked, error.code
    assert_equal({ message: "Embargoes are on a paid plan.", feature: "embargo" }, error.details)
    assert_equal @lifts_at, @page.reload.current_embargo.lifts_at

    error = assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_cancel!(actor: @owner)
    end
    assert_kind_of RecordingStudio::Denial, error
    assert_equal :paywall_locked, error.code
    assert @page.reload.embargo_active?
  end

  test "a missing manage role still raises the permission Unauthorized" do
    register_check { true }

    error = assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_set!({ lifts_at: 5.days.from_now }, actor: @stranger)
    end
    refute_kind_of RecordingStudio::Denial, error
    assert_equal RecordingStudioEmbargo::Copy.t("errors.unauthorized"), error.message
    assert @page.reload.embargo_active?
  end

  test "accessible still forbids an editor when the gate allows" do
    register_check { true }
    sign_in @stranger

    assert RecordingStudioEmbargo.manage_allowed?(recording: @page, actor: @stranger)

    get edit_path
    assert_response :forbidden

    error = assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_set!({ lifts_at: 5.days.from_now }, actor: @stranger)
    end
    assert_includes error.message, "not allowed"
    assert @page.reload.embargo_active?
  end

  test "a lapsed plan refuses clearing and the scheduled lift still runs with no actor" do
    RecordingStudio.register_gate(RecordingStudioEmbargo::MANAGE_GATE, "host.plan") do |actor:, **|
      actor.present? && actor != @owner
    end
    Current.actor = nil

    assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_cancel!(actor: @owner)
    end
    assert_raises(RecordingStudioEmbargo::Unauthorized) do
      @page.embargo_cancel!(actor: nil)
    end
    assert @page.reload.current_embargo.enabled?
    assert @page.embargo_active?
    refute @page.embargo_child_recording.events.exists?(action: "embargo_cancelled")

    travel_to(@lifts_at) do
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, @lifts_at.iso8601(6))
      refute @page.reload.embargo_active?
    end

    child = @page.embargo_child_recording
    assert child.events.exists?(action: "embargo_lifted")
    refute child.events.exists?(action: "embargo_cancelled")
    assert @page.reload.current_embargo.enabled?
    refute RecordingStudioEmbargo.manage_allowed?(recording: @page, actor: nil)
    refute RecordingStudioEmbargo.manage_allowed?(recording: @page, actor: @owner)
  end

  test "cancel still clears the hold when the gate allows" do
    @page.embargo_cancel!(actor: @owner)

    refute @page.reload.embargo_active?
    assert @page.current_embargo.present?
    assert @page.embargo_child_recording.events.exists?(action: "embargo_cancelled")
  end

  test "the management path stays available while the gate denies" do
    register_check { false }
    sign_in @owner

    get root_path(recording_id: @page.id)

    expected = recording_studio_embargo.edit_recording_embargo_path(
      @page,
      return_to: root_path(recording_id: @page.id)
    )
    menu = Nokogiri::HTML(response.body).at_css("#embargo-menu-item")&.to_html.to_s

    assert_includes menu, %(href="#{expected}")
    assert_includes menu, "Embargoed"
    assert @controller.view_context.embargoed?(@page)
    assert_equal edit_path, @controller.view_context.recording_studio_embargo_management_path(@page)
  end

  private

  def frame_headers(frame_id = "pk-editor-xl-screen")
    {
      "Turbo-Frame" => frame_id,
      "Accept" => "text/html, application/xhtml+xml"
    }
  end

  def edit_path
    recording_studio_embargo.edit_recording_embargo_path(@page)
  end

  def update_path
    recording_studio_embargo.recording_embargo_path(@page)
  end

  def embargo_params(time_zone:)
    {
      embargo: {
        enabled: "1",
        lifts_at: @lifts_at.strftime("%Y-%m-%dT%H:%M"),
        time_zone: time_zone,
        accepts_early_access_requests: "1"
      }
    }
  end

  def register_check(&block)
    RecordingStudio.register_gate("embargo.manage", "host.plan", &block)
  end

  def create_user(prefix)
    User.create!(
      email: "#{prefix}-#{SecureRandom.hex(4)}@example.com",
      password: "Password123!",
      password_confirmation: "Password123!"
    )
  end
end
