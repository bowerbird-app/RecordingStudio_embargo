# frozen_string_literal: true

require "test_helper"

class NotificationsTest < Minitest::Test
  FakeTypeRegistry = Struct.new(:types) do
    def registered?(key)
      types.key?(key.to_sym)
    end

    def register(key, **options)
      types[key.to_sym] = options
    end
  end

  def setup
    I18n.load_path << File.expand_path("../config/locales/en.yml", __dir__)
    I18n.reload!
    @original_configuration = RecordingStudioEmbargo.configuration
    RecordingStudioEmbargo.reset_configuration!
    @delivered = []
    remove_fake_notifications!
  end

  def teardown
    remove_fake_notifications!
    RecordingStudioEmbargo.instance_variable_set(:@configuration, @original_configuration)
  end

  def test_notifications_stay_off_when_the_gem_is_absent
    refute defined?(::RecordingStudioNotifications)
    refute RecordingStudioEmbargo::Notifications.available?
    refute RecordingStudioEmbargo::Notifications.register!
    assert_nil RecordingStudioEmbargo::Notifications.enqueue_reminder(Object.new, embargo_at(3.days.from_now))
    assert_nil RecordingStudioEmbargo::Notifications.deliver_reminder!(
      parent_recording_id: "missing",
      expected_lifts_at: Time.current
    )
  end

  def test_register_adds_both_embargo_types
    install_fake_notifications!

    assert RecordingStudioEmbargo::Notifications.register!
    types = RecordingStudioNotifications.notification_types.types

    assert_equal "recording_studio_embargo.notifications.embargo_lifting_soon.title",
                 types.fetch(:embargo_lifting_soon).fetch(:title_key)
    assert_equal "recording_studio_embargo.notifications.embargo_lifted.body",
                 types.fetch(:embargo_lifted).fetch(:body_key)
    assert_equal %i[item time], types.fetch(:embargo_lifting_soon).fetch(:params)
    assert_equal :root, types.fetch(:embargo_lifted).fetch(:scope)
    assert_equal "Embargo lifting soon", I18n.t("recording_studio_embargo.notifications.embargo_lifting_soon.label")
    assert_equal "The embargo on Held page lifted at soon.",
                 I18n.t("recording_studio_embargo.notifications.embargo_lifted.body", item: "Held page", time: "soon")
  end

  def test_lead_time_nil_or_zero_disables_reminders
    RecordingStudioEmbargo.configuration.lift_reminder_lead_time = nil
    assert_nil RecordingStudioEmbargo::Notifications.lead_time

    RecordingStudioEmbargo.configuration.lift_reminder_lead_time = 0
    assert_nil RecordingStudioEmbargo::Notifications.lead_time

    RecordingStudioEmbargo.configuration.lift_reminder_lead_time = 24.hours
    assert_in_delta 24.hours.to_f, RecordingStudioEmbargo::Notifications.lead_time, 0.01
  end

  def test_recipients_keep_managers_with_email_and_honor_a_host_list
    install_fake_notifications!
    manager = fake_actor("1", "editor@example.com")
    viewer = fake_actor("2", "viewer@example.com")
    machine = fake_actor("3", nil)
    parent = fake_parent

    stub_actors_with_access([manager, machine]) do
      assert_equal [manager], RecordingStudioEmbargo::Notifications.recipients_for(parent)
    end

    RecordingStudioEmbargo.configuration.notification_recipients = ->(**) { [viewer, machine] }
    assert_equal [viewer], RecordingStudioEmbargo::Notifications.recipients_for(parent)
  end

  def test_title_and_url_use_host_resolvers_then_safe_fallbacks
    parent = fake_parent(title: "Held page", path: "/pages/held")
    embargo = embargo_at(Time.utc(2026, 3, 12, 14, 0, 0), zone: "America/New_York")

    RecordingStudioEmbargo.configuration.notification_title = ->(recording:) { "Custom #{recording.recordable.title}" }
    RecordingStudioEmbargo.configuration.notification_url = ->(recording:) { "https://example.com/#{recording.id}" }

    attributes = RecordingStudioEmbargo::NotificationNotice.attributes_for(
      :embargo_lifted, parent, embargo, fake_actor("1", "a@example.com")
    )

    assert_equal "Custom Held page", attributes.dig(:params, :item)
    assert_equal "https://example.com/parent-1", attributes[:url]
    assert_includes attributes.dig(:params, :time), "EDT"
    assert_includes attributes[:idempotency_key], parent.id.to_s
    assert_includes attributes[:idempotency_key], "embargo_lifted"
  end

  def test_unsafe_host_url_falls_back_to_the_recordable_path
    parent = fake_parent(title: nil, name: "Named page", path: "/pages/named")
    RecordingStudioEmbargo.configuration.notification_url = ->(recording:) { "//evil.example/#{recording.id}" }

    url = RecordingStudioEmbargo::NotificationNotice.notification_url(parent)

    assert_equal "/pages/named", url
    assert_equal "Named page", RecordingStudioEmbargo::NotificationNotice.item_name(parent)
  end

  private

  def install_fake_notifications!
    registry = FakeTypeRegistry.new({})
    delivered = @delivered
    fake = Module.new
    fake.define_singleton_method(:notification_types) { registry }
    fake.define_singleton_method(:notify) { |**attributes| delivered << attributes }
    Object.const_set(:RecordingStudioNotifications, fake)
  end

  def remove_fake_notifications!
    Object.send(:remove_const, :RecordingStudioNotifications) if defined?(::RecordingStudioNotifications)
  end

  def stub_actors_with_access(actors, &)
    access = actors.map { |actor| Struct.new(:actor).new(actor) }
    unless defined?(::RecordingStudioAccessible)
      fake = Module.new
      Object.const_set(:RecordingStudioAccessible, fake)
      @removed_accessible = true
    end
    RecordingStudioAccessible.stub(:actors_with_access, access, &)
  ensure
    Object.send(:remove_const, :RecordingStudioAccessible) if @removed_accessible
    @removed_accessible = false
  end

  def fake_actor(id, email)
    Struct.new(:id, :email) do
      def persisted?
        true
      end
    end.new(id, email)
  end

  def fake_parent(title: "Held page", name: nil, path: nil)
    recordable = Struct.new(:title, :name, :path).new(title, name, path)
    Struct.new(:id, :recordable, :root_recording).new("parent-1", recordable, nil)
  end

  def embargo_at(lifts_at, zone: "UTC")
    Struct.new(:enabled, :lifts_at, :effective_zone) do
      def enabled?
        enabled
      end
    end.new(true, lifts_at, zone)
  end
end
