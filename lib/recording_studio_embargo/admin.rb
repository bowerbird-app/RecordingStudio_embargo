# frozen_string_literal: true

# One registration unit: the screen, the section, and the widgets.
# rubocop:disable Metrics/ModuleLength, Metrics/ClassLength, Metrics/BlockLength, Naming/PredicateMethod

begin
  require "recording_studio_admin"
rescue LoadError
  # Admin is optional. Hosts that do not mount it skip the section.
end

module RecordingStudioEmbargo
  # Soft registration for Recording Studio Admin. Definitions load only when
  # that gem is present, and an older Admin is refused rather than half-wired.
  module Admin
    MINIMUM_VERSION = "2.23.0"
    SCREEN_KEY = "embargoes"
    WIDGET_KEY = "widgets.recording_studio_embargo.recent"
    ACTIVE_WIDGET_KEY = "widgets.recording_studio_embargo.active"
    LIFTED_WIDGET_KEY = "widgets.recording_studio_embargo.lifted"
    CANCELLED_WIDGET_KEY = "widgets.recording_studio_embargo.cancelled"
    STATUS_OPTIONS = [
      { value: "active", label: "Active" },
      { value: "lifted", label: "Lifted" },
      { value: "cancelled", label: "Cancelled" }
    ].freeze
    STATUS_STYLES = {
      "Active" => :success,
      "Lifted" => :info,
      "Cancelled" => :warning
    }.freeze

    class << self
      def copy(key, **vars)
        scope = "recording_studio_embargo.admin.#{key}"
        return I18n.t(scope, **vars) if defined?(I18n) && I18n.exists?(scope, :en)

        text = locale_copy.fetch(key.to_s)
        vars.empty? ? text : format(text, **vars)
      end

      def locale_copy
        @locale_copy ||= YAML.safe_load_file(
          File.expand_path("../../config/locales/en.yml", __dir__)
        ).fetch("en").fetch("recording_studio_embargo").fetch("admin")
      end

      def ensure_supported_version!
        return unless defined?(::RecordingStudioAdmin::VERSION)

        loaded = Gem::Version.new(::RecordingStudioAdmin::VERSION.to_s)
        minimum = Gem::Version.new(MINIMUM_VERSION)
        return if loaded >= minimum

        raise ConfigurationError,
              "recording_studio_admin #{loaded} is too old. Embargo admin needs #{MINIMUM_VERSION} or newer."
      end

      def available?
        defined?(::RecordingStudioAdmin) && const_defined?(:EmbargoesScreen, false)
      end

      def register!
        return false unless defined?(::RecordingStudioAdmin)

        ensure_supported_version!
        return false unless const_defined?(:EmbargoesScreen, false)

        ::RecordingStudioAdmin.register_widget(ActiveWidget)
        ::RecordingStudioAdmin.register_widget(LiftedWidget)
        ::RecordingStudioAdmin.register_widget(CancelledWidget)
        ::RecordingStudioAdmin.register_widget(RecentWidget)
        ::RecordingStudioAdmin.register_screen(EmbargoesScreen)
        ::RecordingStudioAdmin.register_section(EmbargoesSection)
        true
      end

      def embargoes
        embargo_model = ::RecordingStudioEmbargo::Embargo
        embargo_model.from(embargo_rows_with_recording_created_at, embargo_model.table_name)
      end

      def screen_link(context, status: nil)
        path = context.admin_screen_path(SCREEN_KEY)
        return path if status.blank?

        start_date = embargoes.minimum(:created_at)&.to_date || Date.current
        query = {
          status: status,
          start_date: start_date.iso8601,
          end_date: Date.current.iso8601
        }.to_query
        "#{path}?#{query}"
      end

      def status_count(status)
        status_scope(embargoes, status).count
      end

      def recent_relation
        period = ::RecordingStudioAdmin::Period.from_preset_key(:last_30_days)
        return embargoes unless period&.start_date && period.end_date

        embargoes.where(created_at: period.start_date.beginning_of_day..period.end_date.end_of_day)
      end

      def status_scope(relation, value)
        case value.to_s
        when "active"
          relation.where(enabled: true).where("lifts_at > ?", Time.current)
        when "lifted"
          relation.where(enabled: true).where(lifts_at: ..Time.current)
        when "cancelled"
          relation.where(enabled: false)
        else
          relation
        end
      end

      def status_label(embargo)
        case status_key(embargo)
        when "active" then "Active"
        when "lifted" then "Lifted"
        else "Cancelled"
        end
      end

      def status_badge(label)
        { text: label.to_s, style: STATUS_STYLES.fetch(label.to_s, :default), size: :sm }
      end

      def item_cell(embargo, context)
        name = item_name(embargo)
        path = item_path(embargo)
        view = context.respond_to?(:view_context) ? context.view_context : nil
        return name if path.blank? || view.nil? || !view.respond_to?(:link_to)

        view.link_to(name, path)
      end

      def setter_label(embargo)
        actor = created_event(embargo)&.actor
        return "Unknown" if actor.nil?

        email = actor.email if actor.respond_to?(:email)
        return email if email.present?

        name = actor.name if actor.respond_to?(:name)
        return name if name.present?

        "Unknown"
      end

      def release_label(embargo)
        lifts_at = embargo.lifts_at
        return "No release time" if lifts_at.blank?

        lifts_at.in_time_zone(embargo.effective_zone).strftime("%b %-d, %Y, %-l:%M %p %Z")
      end

      # AdminActivityLogsSupport.date_series is internal. It fills empty days.
      # Current builds already label each point. A later build may return the
      # raw bucket time, and those points are labeled here.
      def created_per_day(relation)
        rows = ::RecordingStudioAdmin::AdminActivityLogsSupport.date_series(
          relation,
          field: :created_at,
          bucket: :day
        )
        label_day_series(rows)
      end

      private

      def embargo_rows_with_recording_created_at
        model = ::RecordingStudioEmbargo::Embargo
        recordings = ::RecordingStudio::Recording.quoted_table_name
        embargoes = model.quoted_table_name
        type = model.connection.quote(model.name)
        columns = (model.column_names - ["created_at"]).map do |name|
          "#{embargoes}.#{model.connection.quote_column_name(name)}"
        end
        join = "INNER JOIN #{recordings} ON #{recordings}.recordable_id = #{embargoes}.id " \
               "AND #{recordings}.recordable_type = #{type}"
        model.joins(join).select(*columns, "#{recordings}.created_at AS created_at")
      end

      def status_key(embargo)
        return "cancelled" unless embargo.enabled?
        return "active" if embargo.active?

        "lifted"
      end

      def item_name(embargo)
        recordable = parent_recordable(embargo)
        return "Item" if recordable.nil?

        title = recordable.title if recordable.respond_to?(:title)
        return title if title.present?

        name = recordable.name if recordable.respond_to?(:name)
        return name if name.present?

        recordable.class.name.to_s.demodulize.presence || "Item"
      end

      def item_path(embargo)
        parent = recording_for(embargo)&.parent_recording
        return if parent.nil?

        explicit_path(parent) || explicit_path(parent.recordable)
      end

      def explicit_path(object)
        return unless object.respond_to?(:path)

        path = object.path
        return unless path.is_a?(String)

        stripped = path.strip
        return if stripped.empty? || stripped.match?(/[[:space:]]/)
        return unless stripped.start_with?("/") && !stripped.start_with?("//")

        stripped
      end

      def parent_recordable(embargo)
        recording_for(embargo)&.parent_recording&.recordable
      end

      def recording_for(embargo)
        return if embargo.nil? || embargo.id.blank?

        ::RecordingStudio::Recording.unscoped.find_by(
          recordable_type: embargo.class.name,
          recordable_id: embargo.id
        )
      end

      def created_event(embargo)
        recording = recording_for(embargo)
        return if recording.nil? || !recording.respond_to?(:events)

        recording.events.reorder(:occurred_at, :created_at).first
      end

      def label_day_series(rows)
        times = rows.map { |row| row[:x] }
        return rows unless times.any? { |value| value.respond_to?(:in_time_zone) }

        labels = ::RecordingStudioAdmin::DateAxisLabels.call(times, bucket: :day)
        rows.each_with_index.map { |row, index| row.merge(x: labels.fetch(index)) }
      end
    end
  end
end

if defined?(RecordingStudioAdmin)
  RecordingStudioEmbargo::Admin.ensure_supported_version!

  module RecordingStudioEmbargo
    module Admin
      ActiveWidget = ::RecordingStudioAdmin::Widget.new(nil, registry_prefix: ACTIVE_WIDGET_KEY) do
        type :number
        title { |_context| RecordingStudioEmbargo::Admin.copy(:active_embargoes) }
        info { |_context| RecordingStudioEmbargo::Admin.copy(:active_info) }
        value { RecordingStudioEmbargo::Admin.status_count("active") }
        hide_change
        hide_period
        link_to { |context| RecordingStudioEmbargo::Admin.screen_link(context, status: "active") }
        link_label { |_context| RecordingStudioEmbargo::Admin.copy(:see_active) }
      end

      LiftedWidget = ::RecordingStudioAdmin::Widget.new(nil, registry_prefix: LIFTED_WIDGET_KEY) do
        type :number
        title { |_context| RecordingStudioEmbargo::Admin.copy(:lifted) }
        info { |_context| RecordingStudioEmbargo::Admin.copy(:lifted_info) }
        value { RecordingStudioEmbargo::Admin.status_count("lifted") }
        hide_change
        hide_period
        link_to { |context| RecordingStudioEmbargo::Admin.screen_link(context, status: "lifted") }
        link_label { |_context| RecordingStudioEmbargo::Admin.copy(:see_lifted) }
      end

      CancelledWidget = ::RecordingStudioAdmin::Widget.new(nil, registry_prefix: CANCELLED_WIDGET_KEY) do
        type :number
        title { |_context| RecordingStudioEmbargo::Admin.copy(:cancelled) }
        info { |_context| RecordingStudioEmbargo::Admin.copy(:cancelled_info) }
        value { RecordingStudioEmbargo::Admin.status_count("cancelled") }
        hide_change
        hide_period
        link_to { |context| RecordingStudioEmbargo::Admin.screen_link(context, status: "cancelled") }
        link_label { |_context| RecordingStudioEmbargo::Admin.copy(:see_cancelled) }
      end

      RecentWidget = ::RecordingStudioAdmin::Widget.new(nil, registry_prefix: WIDGET_KEY) do
        type :chart
        title { |_context| RecordingStudioEmbargo::Admin.copy(:over_time) }
        subtitle do |_context|
          RecordingStudioEmbargo::Admin.copy(:over_time_subtitle, count: RecordingStudioEmbargo::Admin.embargoes.count)
        end
        description do |_context|
          RecordingStudioEmbargo::Admin.copy(
            :widget_description,
            count: RecordingStudioEmbargo::Admin.embargoes.count
          )
        end
        info { |_context| RecordingStudioEmbargo::Admin.copy(:widget_info) }
        value { RecordingStudioEmbargo::Admin.recent_relation.count }
        metadata { { period_label: "Last 30 days" } }
        hide_change
        hide_metric
        chart_type :column
        series do
          [{
            name: RecordingStudioEmbargo::Admin.copy(:series),
            data: RecordingStudioEmbargo::Admin.created_per_day(RecordingStudioEmbargo::Admin.recent_relation)
          }]
        end
        chart_options do
          {
            height: 240,
            plotOptions: { bar: { horizontal: false, columnWidth: "52%" } },
            xaxis: { labels: { show: false }, axisTicks: { show: false } },
            yaxis: { min: 0, forceNiceScale: true, decimalsInFloat: 0 },
            dataLabels: { enabled: false },
            stroke: { width: 0 }
          }
        end
        link_to { |context| RecordingStudioEmbargo::Admin.screen_link(context) }
        link_label { |_context| RecordingStudioEmbargo::Admin.copy(:see_every_embargo) }
      end

      class EmbargoesScreen < ::RecordingStudioAdmin::Screen
        key SCREEN_KEY
        icon :lock_closed
        title "Embargoes"
        subtitle { |_context| RecordingStudioEmbargo::Admin.copy(:subtitle) }

        query { RecordingStudioEmbargo::Admin.embargoes }
        filter :date_range, field: :created_at, default: :last_30_days
        filter :status, label: "Status", options: STATUS_OPTIONS, apply: lambda { |relation, value, _context|
          RecordingStudioEmbargo::Admin.status_scope(relation, value)
        }
        summary { hide_change }

        chart do
          title { |_context| RecordingStudioEmbargo::Admin.copy(:over_time) }
          subtitle { |_context| RecordingStudioEmbargo::Admin.copy(:chart_subtitle) }
          type :column
          series do |context|
            [{
              name: RecordingStudioEmbargo::Admin.copy(:series),
              data: RecordingStudioEmbargo::Admin.created_per_day(context.query_result.relation)
            }]
          end
          options do
            {
              height: 280,
              plotOptions: { bar: { horizontal: false, columnWidth: "48%" } },
              yaxis: { min: 0, forceNiceScale: true, decimalsInFloat: 0 },
              dataLabels: { enabled: false },
              stroke: { width: 0 }
            }
          end
        end

        table do
          title RecordingStudioEmbargo::Admin.copy(:embargoed_items)
          default_sort :created_at, direction: :desc

          column :item, sortable: false, value: ->(row, context) { RecordingStudioEmbargo::Admin.item_cell(row, context) }
          column :set_by, title: "Set by", sortable: false,
                          value: ->(row, _context) { RecordingStudioEmbargo::Admin.setter_label(row) }
          column :lifts_at, title: "Release time",
                            value: ->(row, _context) { RecordingStudioEmbargo::Admin.release_label(row) }
          column :status, sortable: false, display: :badge,
                          header_tooltip: RecordingStudioEmbargo::Admin.copy(:status_tooltip),
                          value: ->(row, _context) { RecordingStudioEmbargo::Admin.status_label(row) },
                          display_options: lambda { |_row, _context, value|
                            RecordingStudioEmbargo::Admin.status_badge(value)
                          }
          column :created_at, title: "Created", display: :timestamp
        end
      end

      class EmbargoesSection < ::RecordingStudioAdmin::Section
        key SCREEN_KEY
        icon :lock_closed
        title "Embargoes"
        subtitle { |_context| RecordingStudioEmbargo::Admin.copy(:subtitle) }

        link :embargoed_items,
             text: ->(_context) { RecordingStudioEmbargo::Admin.copy(:embargoed_items) },
             url: ->(context) { context.admin_screen_path(SCREEN_KEY) },
             style: :primary
        widget ACTIVE_WIDGET_KEY, view_variant: :compact
        widget LIFTED_WIDGET_KEY, view_variant: :compact
        widget CANCELLED_WIDGET_KEY, view_variant: :compact
        widget WIDGET_KEY
      end
    end
  end
end

# rubocop:enable Metrics/ModuleLength, Metrics/ClassLength, Metrics/BlockLength, Naming/PredicateMethod
