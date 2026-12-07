# frozen_string_literal: true

require "test_helper"
require "active_job/test_helper"

class EmbargoChildrenPreloadTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @owner = User.create!(
      email: "owner-#{SecureRandom.hex(4)}@example.com",
      password: "Password123!",
      password_confirmation: "Password123!"
    )
    Current.actor = @owner
    @workspace = Workspace.create!(name: "Embargo preload #{SecureRandom.hex(4)}")
    @root = RecordingStudio.create_root_recording!(@workspace, actor: @owner)
    RecordingStudioAccessible.bootstrap_owner_access!(recording: @root, actor: @owner)
  end

  teardown do
    ActiveJob::Base.queue_adapter = @previous_adapter
    Current.actor = nil
    RecordingStudio.unregister_recording_filter(:embargo_children_none)
    RecordingStudio.unregister_recording_filter(:embargo_children_kept)
    RecordingStudioTrashable::RecordingFilter.register! if defined?(RecordingStudioTrashable::RecordingFilter)
  end

  test "a list of kits without an embargo is one lookup for any size" do
    four = Array.new(4) { make_page }
    eight = Array.new(8) { make_page }

    assert_equal 8, query_count { eight.each(&:embargo_child_recording) }
    assert_equal 8, query_count { eight.each(&:current_embargo) }

    four_queries = query_count { RecordingStudioEmbargo.preload_embargo_children(four) }
    ActiveSupport::CurrentAttributes.clear_all
    eight_queries = query_count { RecordingStudioEmbargo.preload_embargo_children(eight) }

    assert_equal 1, four_queries
    assert_equal 1, eight_queries
    assert_no_queries { eight.each { |page| read_embargo(page) } }
    assert_equal 0, query_count { RecordingStudioEmbargo.preload_embargo_children(eight) }
  end

  test "a list of kits with embargoes stays a constant lookup and keeps the rows" do
    four = Array.new(4) { make_page.tap { |page| set_embargo(page) } }
    eight = Array.new(8) { make_page.tap { |page| set_embargo(page, lifts_at: 4.days.from_now) } }
    eight.each(&:reload)

    assert_equal 8, query_count { eight.each(&:embargo_child_recording) }
    before_reads = query_count { eight.each { |page| read_embargo(page) } }
    # Each kit loads the child, then the embargo row, then both again from embargo_active?: 5 × 8.
    assert_equal 40, before_reads

    four.each(&:reload)
    four_queries = query_count { RecordingStudioEmbargo.preload_embargo_children(four) }
    ActiveSupport::CurrentAttributes.clear_all
    eight_queries = query_count { RecordingStudioEmbargo.preload_embargo_children(eight) }

    assert_equal 2, four_queries
    assert_equal 2, eight_queries
    assert_no_queries do
      eight.each do |page|
        assert page.embargo_active?
        assert page.current_embargo.lifts_at.future?
        assert_equal "America/New_York", page.current_embargo.time_zone
      end
    end
  end

  test "preload matches discarded, expired, cancelled, and duplicate children" do
    empty = make_page
    active = make_page
    expired = make_page
    cancelled = make_page
    discarded = make_page
    replaced = make_page
    duplicate = make_page
    set_embargo(active, lifts_at: 2.days.from_now, time_zone: "America/Chicago", early: false)
    set_embargo(expired)
    expire!(expired)
    set_embargo(cancelled)
    cancelled.embargo_cancel!(actor: @owner)
    set_embargo(discarded)
    discarded.embargo_child_recording.update_columns(trashed_at: Time.current)
    set_embargo(replaced, lifts_at: 6.days.from_now)
    replaced.embargo_child_recording.update_columns(trashed_at: Time.current)
    set_embargo(replaced, lifts_at: 7.days.from_now, time_zone: "Europe/Berlin")
    set_embargo(duplicate, lifts_at: 8.days.from_now)
    add_embargo_child(duplicate, lifts_at: 9.days.from_now)

    pages = [empty, active, expired, cancelled, discarded, replaced, duplicate]
    pages.each(&:reload)
    expected = pages.to_h { |page| [page.id, fresh_snapshot(page)] }

    assert expected[active.id][:active]
    refute expected[expired.id][:active]
    assert expected[expired.id][:embargo_id]
    assert_equal expected[expired.id][:lifts_at], expired_stamp
    refute expected[cancelled.id][:active]
    assert expected[cancelled.id][:embargo_id]
    refute expected[cancelled.id][:enabled]
    refute expected[discarded.id][:embargo_id]
    assert expected[replaced.id][:active]
    assert_equal "Europe/Berlin", expected[replaced.id][:time_zone]
    kept_ids = duplicate.child_recordings.of_type(RecordingStudioEmbargo::Embargo).kept.pluck(:id)
    assert_equal 2, kept_ids.size
    assert_equal kept_ids.min, expected[duplicate.id][:child_id]

    ActiveSupport::CurrentAttributes.clear_all
    mix_queries = query_count { RecordingStudioEmbargo.preload_embargo_children(pages) }
    assert_equal 2, mix_queries
    assert_no_queries do
      pages.each { |page| assert_equal expected[page.id], snapshot(page) }
    end
  end

  test "loaded child recordings answer with no further embargo queries" do
    pages = [make_page, make_page, make_page]
    set_embargo(pages[0], lifts_at: 2.days.from_now, time_zone: "Australia/Sydney")
    set_embargo(pages[1])
    expire!(pages[1])
    set_embargo(pages[2])
    pages[2].embargo_child_recording.update_columns(trashed_at: Time.current)
    pages.each(&:reload)
    expected = pages.to_h { |page| [page.id, fresh_snapshot(page)] }
    ActiveSupport::CurrentAttributes.clear_all
    load_children(pages)

    assert_no_queries do
      pages.each { |page| assert_equal expected[page.id], snapshot(page) }
    end
  end

  test "loaded children follow Recording.kept for a trashed embargo" do
    page = make_page
    set_embargo(page)
    child = page.embargo_child_recording
    child.update_columns(trashed_at: Time.current)
    page.reload
    load_children([page])

    RecordingStudio.unregister_recording_filter(:trashable)
    assert_no_queries { assert_equal child.id, page.embargo_child_recording.id }

    RecordingStudio.register_recording_filter(
      :embargo_children_kept,
      sql: ->(table) { "#{table}.trashed_at IS NULL" }
    ) { |recordings| recordings.where(trashed_at: nil) }

    assert_no_queries { assert_nil page.embargo_child_recording }
  end

  test "an unfamiliar kept filter still uses the embargo query" do
    page = make_page
    set_embargo(page)
    page.reload
    load_children([page])
    RecordingStudio.register_recording_filter(
      :embargo_children_none,
      sql: ->(_table) { "1=0" }
    ) { |recordings| recordings.where(Arel.sql("1=0")) }

    fresh = RecordingStudio::Recording.find(page.id)
    assert_nil fresh.embargo_child_recording
    assert_nil page.embargo_child_recording
  end

  test "setting or cancelling an embargo after preload reads the new row" do
    page = make_page
    lifts_at = 5.days.from_now.change(usec: 0)
    RecordingStudioEmbargo.preload_embargo_children([page])
    assert_nil page.current_embargo

    set_embargo(page, lifts_at: lifts_at, time_zone: "Asia/Tokyo", early: false)
    assert page.embargo_active?
    assert_equal lifts_at.to_i, page.current_embargo.lifts_at.to_i
    assert_equal "Asia/Tokyo", page.current_embargo.time_zone
    refute page.current_embargo.accepts_early_access_requests

    RecordingStudioEmbargo.preload_embargo_children([page])
    page.embargo_cancel!(actor: @owner)
    refute page.embargo_active?
    assert page.current_embargo.present?
    refute page.current_embargo.enabled?
    assert_equal lifts_at.to_i, page.current_embargo.lifts_at.to_i
  end

  test "the memo clears with the request" do
    page = make_page
    RecordingStudioEmbargo.preload_embargo_children([page])
    assert_no_queries { assert_nil page.embargo_child_recording }

    ActiveSupport::CurrentAttributes.clear_all
    assert_equal 1, query_count { page.embargo_child_recording }
  end

  private

  def make_page
    @root.record(Page, actor: @owner, parent_recording: @root) do |page|
      page.title = "Kit #{SecureRandom.hex(4)}"
    end
  end

  def set_embargo(page, lifts_at: 3.days.from_now, time_zone: "America/New_York", early: true)
    page.embargo_set!(
      {
        enabled: true,
        lifts_at: lifts_at,
        time_zone: time_zone,
        accepts_early_access_requests: early
      },
      actor: @owner
    )
  end

  def add_embargo_child(page, lifts_at:)
    @root.record(RecordingStudioEmbargo::Embargo, actor: @owner, parent_recording: page) do |embargo|
      embargo.apply_configuration!(
        enabled: true,
        lifts_at: lifts_at,
        time_zone: "Pacific/Auckland",
        accepts_early_access_requests: false
      )
    end
  end

  def expire!(page)
    RecordingStudioEmbargo::Embargo.where(id: page.current_embargo.id).update_all(lifts_at: expired_time)
  end

  def expired_time
    @expired_time ||= 2.hours.ago.change(usec: 0)
  end

  def expired_stamp
    expired_time.to_i
  end

  def load_children(recordings)
    ActiveRecord::Associations::Preloader.new(
      records: recordings,
      associations: { child_recordings: :recordable }
    ).call
  end

  def fresh_snapshot(recording)
    snapshot(RecordingStudio::Recording.find(recording.id))
  end

  def snapshot(recording)
    embargo = recording.current_embargo
    {
      child_id: recording.embargo_child_recording&.id,
      embargo_id: embargo&.id,
      enabled: embargo&.enabled?,
      lifts_at: embargo&.lifts_at&.to_i,
      time_zone: embargo&.time_zone,
      early: embargo&.accepts_early_access_requests,
      active: recording.embargo_active?
    }
  end

  def read_embargo(recording)
    recording.embargo_child_recording
    recording.current_embargo
    recording.embargo_active?
  end

  def query_count(&block)
    ActiveRecord::Base.lease_connection.materialize_transactions
    counter = ActiveRecord::Assertions::QueryAssertions::SQLCounter.new
    ActiveRecord::Base.uncached do
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    end
    counter.log.size
  end
end
