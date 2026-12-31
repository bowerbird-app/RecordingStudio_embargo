# Migration Notes

## Current requirements

- Ruby 3.3 or newer
- Rails 8.1 or newer
- Recording Studio `>= 7.12`, `< 8.0` (dummy and root GitHub tag `v7.17.0`, `~> 7.17`). `recording_studio_deny` answers a manage-gate denial inside a Turbo Frame. Recording Studio 6.7 requires Rails `>= 8.1.4.1`. Recording Studio 6.9 requires `recording_studio_events.root_recording_id`. The dummy copies core migration `20261114090000_add_root_recording_id_to_recording_studio_events`. Core 7 adds no migration for the root split. Hosts MUST run the Recording Studio 7.4, 7.5, and 7.7 migrations if they have not (`add_recording_studio_recordings_root_type_creation_index`, `enforce_recording_studio_recording_root_invariant`, and `replace_recording_studio_recordings_root_index`). This gem does not copy those three into the dummy. `root_recording_for` only finds a root and returns `nil` when it is missing. Create one with `create_root_recording!(recordable, actor:)`. A later call returns the existing root. This gem does not depend on Trashable.
- On Recording Studio 6.5 and newer, set `config.authorize_write` and pass an actor on each write. The dummy allows a write when the actor is present. A scheduled lift uses the actor stored on the embargo recording. Leave `allow_unauthorized_writes` unset.
- Accessible, when the host uses the default editor authorizer. The gem does not read audiences, and it does not decide who can see a recording
- FlatPack `>= 0.1.335` when the host renders the editor (`List::Item` `title:` / `subtitle:` slots and `FlatPack::Text`). The dummy pins GitHub tag `v0.5.42` (`~> 0.5`). `render_embargo_notice` still needs FlatPack `>= 0.1.315` for Card `background:`, `border:`, and `shadow:`. The gemspec requires `flat_pack >= 0.1.335`. flat_pack 0.2.0 is supported; hosts moving to 0.2 must remove the manual `flat_pack/heroicons` importmap pin and any `flat-pack--icon` controller registration. Hosts moving to FlatPack 0.5 rebuild Tailwind. Hosts that stay on 0.1.x keep resolving.
- `view_component` `>= 4.14, < 5`. The dummy locks `4.19.0`.

`RecordingStudio::UsesDefaultLayout` is gone. Engine controllers call `recording_studio_layout { RecordingStudioEmbargo.configuration.layout }`. `config.layout` defaults to `nil`. `nil` follows `RecordingStudio.configuration.layout`, then `"recording_studio/default_layout"`. `false` renders with no layout. A callable is invoked as `call(controller:)` and must return a String, `nil`, or `false`.

Page headings are `content_for :title` and `content_for :subtitle`. Back and close use `flat_pack_page_nav`. A Turbo Frame request still renders the editor heading inside the frame, because the frame has no page layout.

Publishable, Downloadable, and Presskits are optional. Embargo does not read their tables.

## Admin

No migration. Recording Studio Admin 2.23.0 or newer loads an Embargoes section from this gem. It stays hidden until the admin root enables `section :embargoes`. The screen reads the existing embargo row (`enabled`, `lifts_at`, `time_zone`) and does not add columns. An embargo that is turned off is Cancelled. An embargo whose release time has passed is Lifted. An embargo whose release time is still ahead is Active. Hosts without Admin skip the section. An older Admin gem raises `RecordingStudioEmbargo::ConfigurationError` when this gem loads.

## Schema

`recording_studio_embargo_embargoes` stores `enabled`, `lifts_at`, `time_zone`, and `accepts_early_access_requests` (boolean). `accepts_early_access_requests` means people without access can ask for early access. It does not change who can see the recording. The row is a child recordable. There is no unique index on the embargo recording. `Services::Embargoes::Upsert` locks the parent and uses `Recording.kept` to revise the kept embargo child, or to record a new one when none is kept. A trashed embargo does not block a new one once a filter excludes it from `kept`. With no filter registered, `kept` still includes that row and the save revises it. Revisions reuse the kept recording. `index_rs_embargo_child_per_parent` is dropped if an older install created it. There is no production data to backfill. Preview and hidden are not stored here.

## Manage gate

`embargo.manage` runs before the editor is shown, before `embargo_set!`, and before `embargo_cancel!`. Embargo registers no check. With none registered, the gate allows. The Accessible manage role is a separate check, and both have to pass. A denied gate refuses a clear, including a lapsed plan or a missing actor. The scheduled lift does not consult the gate and does not take an actor.

```ruby
RecordingStudio.register_gate("embargo.manage", "host.plan") do |actor:, recording:, **|
  if plan_allows_embargo?(actor)
    true
  else
    RecordingStudio::GateDecision.deny(
      redirect_to: "/plans",
      code: :paywall_locked,
      details: { message: "Embargoes are on a paid plan.", feature: "embargo" }
    )
  end
end
```

When the deny includes a `code`, `embargo_set!` and `embargo_cancel!` raise `Unauthorized` that is also a `RecordingStudio::Denial` with that code and details. A deny with no code, or a missing Accessible manage role, still raises the permission `Unauthorized`.

`redirect_to` has to be a same-origin path. A full-page editor visit redirects there. A Turbo Frame request renders that denial inside the frame. `details[:title]`, `details[:subtitle]`, and `details[:button]` are the panel words. Blank fields use Recording Studio's `recording_studio.gates.denied` copy. The button opens the path as a full page. A denial with no same-origin location stays forbidden. Consumers call `RecordingStudioEmbargo.manage_allowed?(recording:, actor:)` when they should hide their own Embargo control or refuse their own API. `manage_decision(recording:, actor:)` returns the gate decision. `recording_studio_embargo_management_path` does not hide itself.

## Host linking

Hosts link to the editor with `recording_studio_embargo_management_path(recording, return_to:)`. `embargoed?(recording)` reports an active hold. The editor is the same view as a page or inside a host Turbo Frame. Embargo does not render a modal and does not replace host markup after save. A full-page save redirects to a same-origin `return_to`, or back to the editor. A frame save responds with a morphing page refresh.

`config.broadcast_page_refresh` defaults to true. When turbo-rails is loaded, create, update, cancel, and a scheduled lift broadcast `Turbo::StreamsChannel.broadcast_refresh_to(recording)`. Set it to false to skip that broadcast. Those same events touch the parent recording so fragment caches keyed on it rebuild.

`render_embargo_button`, `EmbargoButton`, and its wrapper id are gone. `render_embargo_notice` is unchanged.

## Install

From the host app:

```bash
bin/rails generate recording_studio_embargo:install
bin/rails generate recording_studio_embargo:migrations
bin/rails db:migrate
```

The install generator mounts the engine, copies `config/initializers/recording_studio_embargo.rb`, and adds the engine views to the Tailwind source when `app/assets/tailwind/application.css` imports Tailwind. Opt a recordable in with `include RecordingStudio::Capabilities::Embargo`.

Embargo does not copy an embargo when a parent recording is duplicated. `RecordingStudioEmbargo.can_manage?(recording:, actor:)` is the Accessible manage role and `embargo.manage` together. To keep a window on a copy, call `embargo_set!` with the source's `lifts_at`, `time_zone`, and `accepts_early_access_requests`.

## Verification

```bash
bundle install
BUNDLE_GEMFILE=test/dummy/Gemfile bundle install
bundle exec rake test:all
```

Run the dummy app from its directory:

```bash
cd test/dummy
bin/dev
```
