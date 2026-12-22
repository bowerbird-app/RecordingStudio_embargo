# This file should ensure the existence of records required to run the application in every environment (production,
# development, test). The code here should be idempotent so that it can be executed at any point in every environment.
# The data can then be loaded with the bin/rails db:seed command (or created alongside the database with db:setup).

find_or_record_child = lambda do |recordable, root_recording, parent_recording, actor|
  RecordingStudio::Recording.kept.find_by(
    root_recording: root_recording,
    parent_recording: parent_recording,
    recordable: recordable
  ) || RecordingStudio.record!(
    action: "created",
    recordable: recordable,
    root_recording: root_recording,
    parent_recording: parent_recording,
    actor: actor
  ).recording
end

# Create the admin user
user = User.find_or_create_by!(email: "admin@admin.com") do |u|
  u.password = "Password"
  u.password_confirmation = "Password"
end
editor = User.find_or_create_by!(email: "editor@example.com") do |u|
  u.password = "Password"
  u.password_confirmation = "Password"
end

# Create the workspace recordables
workspace = Workspace.find_or_create_by!(name: "Studio Workspace")
accessible_workspace = Workspace.find_or_create_by!(name: "Client Workspace")
private_workspace = Workspace.find_or_create_by!(name: "Private Workspace")
folder = Folder.find_or_create_by!(name: "Product Docs")
page = Page.find_or_create_by!(title: "Getting Started")
launch_notes = Page.find_or_create_by!(title: "Launch notes")
press_release = Page.find_or_create_by!(title: "Press release")
questions = Page.find_or_create_by!(title: "Questions and answers")
roadmap = Page.find_or_create_by!(title: "Roadmap")
archive_note = Page.find_or_create_by!(title: "Archive note")

previous_actor = Current.actor
Current.actor = user

begin
  # Create the root recording
  root_recording = RecordingStudio.create_root_recording!(workspace, actor: user)
  accessible_root_recording = RecordingStudio.create_root_recording!(accessible_workspace, actor: user)
  private_root_recording = RecordingStudio.create_root_recording!(private_workspace, actor: user)

  folder_recording = find_or_record_child.call(folder, root_recording, root_recording, user)

  unless RecordingStudioAccessible.authorized?(actor: user, recording: root_recording, role: :admin)
    RecordingStudioAccessible.bootstrap_owner_access!(recording: root_recording, actor: user)
  end
  unless RecordingStudioAccessible.authorized?(actor: editor, recording: root_recording, role: :admin)
    RecordingStudioAccessible.grant_access(recording: root_recording, actor: editor, role: :admin, manager_actor: user)
  end

  admin_recordable = AdminRoot.find_or_create_by!(name: "Admin")
  admin_root = RecordingStudio.create_root_recording!(admin_recordable, actor: user)
  unless RecordingStudioAccessible.authorized?(actor: user, recording: admin_root, role: :admin)
    RecordingStudioAccessible.bootstrap_owner_access!(recording: admin_root, actor: user)
  end

  hold = lambda do |recordable, days_ago:, zone:, actor:, state:|
    recording = find_or_record_child.call(recordable, root_recording, folder_recording, actor)
    recording.embargo_set!(
      {
        enabled: true,
        lifts_at: 4.days.from_now,
        time_zone: zone,
        accepts_early_access_requests: recordable == page
      },
      actor: actor
    )
    recording.embargo_cancel!(actor: actor) if state == :cancelled

    lifts_at = state == :lifted ? 1.day.ago : 5.days.from_now
    created_at = days_ago.zero? ? Time.current : days_ago.days.ago.change(hour: 12)
    RecordingStudioEmbargo::Embargo.where(id: recording.current_embargo.id).update_all(
      lifts_at: lifts_at,
      time_zone: zone,
      created_at: created_at,
      updated_at: created_at
    )
    RecordingStudio::Recording.unscoped.where(id: recording.embargo_child_recording.id).update_all(
      created_at: created_at,
      updated_at: created_at
    )
  end

  hold.call(page, days_ago: 0, zone: "America/New_York", actor: user, state: :active)
  hold.call(launch_notes, days_ago: 2, zone: "America/Chicago", actor: editor, state: :active)
  hold.call(press_release, days_ago: 5, zone: "America/New_York", actor: user, state: :lifted)
  hold.call(questions, days_ago: 9, zone: "UTC", actor: editor, state: :cancelled)
  hold.call(roadmap, days_ago: 16, zone: "Europe/London", actor: user, state: :active)
  hold.call(archive_note, days_ago: 40, zone: "UTC", actor: user, state: :active)
ensure
  Current.actor = previous_actor
end

puts "Seeded: admin@admin.com / Password"
puts "Seeded: Workspace '#{workspace.name}' with root recording ##{root_recording.id}"
puts "Seeded: Workspace '#{accessible_workspace.name}' with root recording ##{accessible_root_recording.id}"
puts "Seeded: Workspace '#{private_workspace.name}' with root recording ##{private_root_recording.id}"
puts "Seeded: Folder '#{folder.name}' and pages under embargo until a release time"
