# frozen_string_literal: true

module RecordingStudioEmbargo
  # Kept embargo children for one request, keyed by parent recording id.
  # CurrentAttributes clears the memo when the request ends.
  module EmbargoChildren
    TABLE = "recording_studio_recordings"

    module_function

    def preload(recordings)
      missing = parent_recordings(recordings).reject { |parent| remembered?(parent) }
      return if missing.empty?

      loaded, pending = missing.partition { |parent| parent.association(:child_recordings).loaded? }
      chosen = []
      pending.concat(remember_loaded(loaded, chosen))
      remember_query(pending, chosen)
      warm_recordables(chosen)
    end

    def read(recording)
      return unless recording.respond_to?(:child_recordings)
      return remembered_child(recording) if remembered?(recording)
      return from_loaded(recording) if recording.association(:child_recordings).loaded?

      query_one(recording)
    end

    def forget(recording)
      return if recording.blank? || !recording.respond_to?(:id) || recording.id.blank?

      store.delete(recording.id.to_s)
    end

    def parent_recordings(recordings)
      Array(recordings).compact.select { |recording| parent?(recording) }.uniq { |recording| recording.id.to_s }
    end

    def parent?(recording)
      recording.respond_to?(:child_recordings) && recording.id.present?
    end

    def remembered?(recording)
      store.key?(recording.id.to_s)
    end

    def remembered_child(recording)
      store[recording.id.to_s]
    end

    def store
      return Memo.embargo_children if Memo.embargo_children

      Memo.embargo_children = {}
    end

    def remember_loaded(parents, chosen)
      parents.filter_map { |parent| remember_one_loaded(parent, chosen) }
    end

    def remember_one_loaded(parent, chosen)
      child = choose_loaded(parent)
      return parent if child == :query

      chosen << child if child
      store[parent.id.to_s] = child
      nil
    end

    def choose_loaded(parent)
      typed = embargo_targets(parent)
      return nil if typed.empty?

      kept = memory_kept(typed)
      return :query if kept.nil?

      kept.min_by { |child| child.id.to_s }
    end

    def from_loaded(parent)
      child = choose_loaded(parent)
      return query_one(parent) if child == :query

      child
    end

    def embargo_targets(parent)
      parent.association(:child_recordings).target.select { |child| child.recordable_type == Embargo.name }
    end

    def memory_kept(records)
      EmbargoChildMemory.kept(records)
    end

    def remember_query(parents, chosen)
      return if parents.empty?

      grouped = load_children(parents).group_by { |child| child.parent_recording_id.to_s }
      parents.each { |parent| remember_queried(parent, grouped, chosen) }
    end

    def remember_queried(parent, grouped, chosen)
      child = grouped[parent.id.to_s]&.first
      chosen << child if child
      store[parent.id.to_s] = child
    end

    def load_children(parents)
      relation = RecordingStudio::Recording.where(parent_recording_id: parents.map(&:id)).of_type(Embargo).kept
      relation = relation.order(:id) if relation.order_values.empty?
      relation.includes(:recordable).to_a
    end

    def query_one(recording)
      recording.child_recordings.of_type(Embargo).kept.first
    end

    def warm_recordables(children)
      missing = children.uniq.compact.reject { |child| child.association(:recordable).loaded? }
      return if missing.empty?

      ActiveRecord::Associations::Preloader.new(records: missing, associations: :recordable).call
    end

    class Memo < ActiveSupport::CurrentAttributes
      attribute :embargo_children
    end
  end

  # In-memory Recording.kept for a loaded association.
  # Falls back to the query when the filter is not "all rows" or "trashed_at IS NULL",
  # or when .kept already has an order.
  module EmbargoChildMemory
    TABLE = EmbargoChildren::TABLE

    module_function

    def kept(records)
      return nil unless RecordingStudio::Recording.kept.order_values.empty?

      case mode
      when :all then records
      when :untrashed then records.select { |record| untrashed?(record) }
      end
    end

    def untrashed?(record)
      !record.respond_to?(:trashed_at) || record.trashed_at.nil?
    end

    def mode
      parts = RecordingStudio.kept_sql(TABLE).split(/\s+AND\s+/i).map { |part| part.downcase.gsub(/["()\s]/, "") }
      return :all if parts.all? { |part| part == "1=1" }
      return :untrashed if parts.all? { |part| part == "#{TABLE}.trashed_atisnull" }

      nil
    end
  end
end
