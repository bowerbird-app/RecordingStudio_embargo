# frozen_string_literal: true

require "test_helper"
require "active_job/test_helper"
require "recording_studio_trashable"
require "recording_studio_trashable/recording_filter"

module EmbargoNotificationsTrashColumns
  def self.ensure!
    recording = RecordingStudio::Recording
    connection = recording.connection
    changed = false

    unless connection.column_exists?(recording.table_name, :trash_root)
      connection.add_column recording.table_name, :trash_root, :boolean, default: false, null: false
      changed = true
    end
    unless connection.column_exists?(recording.table_name, :purge_at)
      connection.add_column recording.table_name, :purge_at, :datetime
      changed = true
    end
    recording.reset_column_information if changed
  end
end

EmbargoNotificationsTrashColumns.ensure!

class EmbargoNotificationsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  FakeTypeRegistry = Struct.new(:types) do
    def registered?(key)
      types.key?(key.to_sym)
    end

    def register(key, **options)
      types[key.to_sym] = options
    end
  end

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    RecordingStudio.enable_capability(:trashable, on: Page)
    RecordingStudio.enable_capability(:accessible, on: Page)
    RecordingStudioTrashable::RecordingFilter.register!
    @owner = create_user("owner")
    @editor = create_user("editor")
    @admin = create_user("admin")
    @viewer = create_user("viewer")
    @direct_editor = create_user("direct")
    workspace = Workspace.create!(name: "Notify #{SecureRandom.hex(4)}")
    @root = RecordingStudio.create_root_recording!(workspace, actor: @owner)
    @page = @root.record(Page, actor: @owner, parent_recording: @root) do |page|
      page.title = "Held page #{SecureRandom.hex(4)}"
    end
    RecordingStudioAccessible.bootstrap_owner_access!(recording: @root, actor: @owner)
    grant(@editor, :edit)
    grant(@admin, :admin)
    grant(@viewer, :view)
    grant(@direct_editor, :edit, recording: @page)
    @delivered = []
    @original_lead = RecordingStudioEmbargo.configuration.lift_reminder_lead_time
    @original_recipients = RecordingStudioEmbargo.configuration.notification_recipients
    @original_url = RecordingStudioEmbargo.configuration.notification_url
    @original_title = RecordingStudioEmbargo.configuration.notification_title
  end

  teardown do
    disable_page_accessible!
    remove_fake_notifications!
    RecordingStudioEmbargo.configuration.lift_reminder_lead_time = @original_lead
    RecordingStudioEmbargo.configuration.notification_recipients = @original_recipients
    RecordingStudioEmbargo.configuration.notification_url = @original_url
    RecordingStudioEmbargo.configuration.notification_title = @original_title
    ActiveJob::Base.queue_adapter = @previous_adapter
    Current.actor = nil
  end

  test "without Notifications the lift still records and no reminder job is scheduled" do
    refute defined?(::RecordingStudioNotifications)
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)

    assert_enqueued_with(job: RecordingStudioEmbargo::LiftTransitionJob)
    assert_no_enqueued_jobs only: RecordingStudioEmbargo::LiftReminderJob

    travel_to(lifts_at) do
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, lifts_at.iso8601(6))
    end

    assert_equal 1, lift_events.count
  end

  test "saving an embargo schedules the reminder a day before lifts_at" do
    install_fake_notifications!
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)
    stored = @page.current_embargo.lifts_at

    assert_enqueued_with(
      job: RecordingStudioEmbargo::LiftReminderJob,
      args: [@page.id.to_s, stored.iso8601(6)],
      at: stored - 24.hours
    )
  end

  test "the reminder and the lift notify managers and skip viewers" do
    install_fake_notifications!
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at, time_zone: "America/New_York")
    stored = @page.current_embargo.lifts_at

    travel_to(stored - 24.hours) do
      RecordingStudioEmbargo::LiftReminderJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end

    reminder_ids = recipient_ids(:embargo_lifting_soon)
    assert_includes reminder_ids, @owner.id
    assert_includes reminder_ids, @editor.id
    assert_includes reminder_ids, @admin.id
    assert_includes reminder_ids, @direct_editor.id
    refute_includes reminder_ids, @viewer.id
    reminder = @delivered.find { |notice| notice[:notification_type] == :embargo_lifting_soon }
    assert_equal @page.recordable.title, reminder.dig(:params, :item)
    assert_includes reminder.dig(:params, :time), stored.in_time_zone("America/New_York").strftime("%Z")
    assert reminder[:url].to_s.start_with?("/")

    travel_to(stored) do
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end

    lifted_ids = recipient_ids(:embargo_lifted)
    assert_equal reminder_ids.sort, lifted_ids.sort
    assert_equal 1, lift_events.count
  end

  test "a host can replace recipients, the item name, and the link" do
    install_fake_notifications!
    RecordingStudioEmbargo.configuration.notification_recipients = ->(recording:) { [@editor] }
    RecordingStudioEmbargo.configuration.notification_title = ->(recording:) { "Custom #{recording.recordable.title}" }
    RecordingStudioEmbargo.configuration.notification_url = ->(recording:) { "/custom/#{recording.id}" }
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)
    stored = @page.current_embargo.lifts_at

    travel_to(stored) do
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end

    notice = @delivered.find { |entry| entry[:notification_type] == :embargo_lifted }
    assert_equal [@editor.id], recipient_ids(:embargo_lifted)
    assert_equal "Custom #{@page.recordable.title}", notice.dig(:params, :item)
    assert_equal "/custom/#{@page.id}", notice[:url]
  end

  test "a reschedule leaves the old reminder as a no-op" do
    install_fake_notifications!
    first_lift = 3.days.from_now.change(usec: 0)
    second_lift = 5.days.from_now.change(usec: 0)
    activate!(lifts_at: first_lift)
    first_stored = @page.current_embargo.lifts_at
    @page.embargo_set!({ lifts_at: second_lift }, actor: @owner)
    second_stored = @page.reload.current_embargo.lifts_at

    travel_to(first_stored - 24.hours) do
      RecordingStudioEmbargo::LiftReminderJob.perform_now(@page.id.to_s, first_stored.iso8601(6))
    end
    assert_empty @delivered

    travel_to(second_stored - 24.hours) do
      RecordingStudioEmbargo::LiftReminderJob.perform_now(@page.id.to_s, second_stored.iso8601(6))
    end
    assert recipient_ids(:embargo_lifting_soon).any?
  end

  test "a cancelled embargo sends neither notice" do
    install_fake_notifications!
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)
    stored = @page.current_embargo.lifts_at
    @page.embargo_cancel!(actor: @owner)

    travel_to(stored - 24.hours) do
      RecordingStudioEmbargo::LiftReminderJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end
    travel_to(stored) do
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end

    assert_empty @delivered
    assert_empty lift_events
  end

  test "a trashed recording sends neither notice and restore schedules a future reminder" do
    install_fake_notifications!
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)
    stored = @page.current_embargo.lifts_at
    trash_page!

    travel_to(stored - 24.hours) do
      RecordingStudioEmbargo::LiftReminderJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end
    travel_to(stored) do
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end
    assert_empty @delivered

    clear_enqueued_jobs
    restore_page!
    assert_enqueued_with(
      job: RecordingStudioEmbargo::LiftReminderJob,
      args: [@page.id.to_s, stored.iso8601(6)]
    )
  end

  test "restore after the reminder time does not fire a stale reminder" do
    install_fake_notifications!
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)
    stored = @page.current_embargo.lifts_at
    trash_page!
    clear_enqueued_jobs

    travel_to(stored - 2.hours) { restore_page! }

    assert_no_enqueued_jobs only: RecordingStudioEmbargo::LiftReminderJob
    assert_enqueued_with(job: RecordingStudioEmbargo::LiftTransitionJob)
    assert_empty @delivered
  end

  test "a release inside the lead window skips the reminder" do
    install_fake_notifications!
    lifts_at = 2.hours.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)

    assert_enqueued_with(job: RecordingStudioEmbargo::LiftTransitionJob)
    assert_no_enqueued_jobs only: RecordingStudioEmbargo::LiftReminderJob
  end

  test "a nil lead time disables reminders" do
    install_fake_notifications!
    RecordingStudioEmbargo.configuration.lift_reminder_lead_time = nil
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)

    assert_no_enqueued_jobs only: RecordingStudioEmbargo::LiftReminderJob
  end

  test "the same lift does not notify a recipient twice" do
    install_fake_notifications!
    lifts_at = 3.days.from_now.change(usec: 0)
    activate!(lifts_at: lifts_at)
    stored = @page.current_embargo.lifts_at

    travel_to(stored) do
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, stored.iso8601(6))
      RecordingStudioEmbargo::LiftTransitionJob.perform_now(@page.id.to_s, stored.iso8601(6))
    end

    keys = @delivered.select { |notice| notice[:notification_type] == :embargo_lifted }.map { |notice| notice[:idempotency_key] }
    assert_equal keys.uniq, keys
    assert_equal recipient_ids(:embargo_lifted).uniq, recipient_ids(:embargo_lifted)
  end

  private

  def install_fake_notifications!
    registry = FakeTypeRegistry.new({})
    delivered = @delivered
    fake = Module.new
    fake.define_singleton_method(:notification_types) { registry }
    fake.define_singleton_method(:notify) do |**attributes|
      key = [attributes[:recipient].id, attributes[:idempotency_key]]
      return if delivered.any? { |notice| [notice[:recipient].id, notice[:idempotency_key]] == key }

      delivered << attributes
    end
    Object.const_set(:RecordingStudioNotifications, fake)
    RecordingStudioEmbargo::Notifications.register!
  end

  def remove_fake_notifications!
    Object.send(:remove_const, :RecordingStudioNotifications) if defined?(::RecordingStudioNotifications)
  end

  def disable_page_accessible!
    RecordingStudio.synchronize_capabilities do
      capabilities = RecordingStudio.configuration.instance_variable_get(:@capabilities)
      capabilities["Page"]&.delete(:accessible)
    end
  end

  def recipient_ids(type)
    @delivered.select { |notice| notice[:notification_type] == type }.map { |notice| notice[:recipient].id }
  end

  def create_user(prefix)
    User.create!(
      email: "#{prefix}-#{SecureRandom.hex(4)}@example.com",
      password: "Password123!",
      password_confirmation: "Password123!"
    )
  end

  def grant(user, role, recording: @root)
    result = RecordingStudioAccessible.grant_access(
      recording: recording,
      actor: user,
      role: role,
      manager_actor: @owner
    )
    raise result.error if result.failure?
  end

  def activate!(lifts_at:, time_zone: "UTC")
    @page.embargo_set!(
      {
        enabled: true,
        lifts_at: lifts_at,
        time_zone: time_zone,
        accepts_early_access_requests: false
      },
      actor: @owner
    )
  end

  def trash_page!
    @page.recording_studio_trashable_trash!(actor: @editor)
  end

  def restore_page!
    @page.recording_studio_trashable_restore!(actor: @editor)
  end

  def lift_events
    recording_ids = @page.child_recordings.of_type(RecordingStudioEmbargo::Embargo).select(:id)
    RecordingStudio::Event.where(recording_id: recording_ids, action: "embargo_lifted")
  end
end
