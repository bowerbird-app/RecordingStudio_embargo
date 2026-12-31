# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in recording_studio_embargo.gemspec
gemspec

# recording_studio is not published to RubyGems; resolve the gemspec pin from GitHub.
gem "flat_pack", "~> 0.5", github: "bowerbird-app/flatpack", tag: "v0.5.42"
gem "recording_studio", "~> 7.17", github: "bowerbird-app/RecordingStudio", tag: "v7.17.0"
gem "view_component", "4.19.0"

# recording_studio_admin is not published to RubyGems. The gemspec development
# dependency resolves from this pin. Logs, Accessible, Trashable, Metrics, and
# Orderable are Admin's unpublished dependencies.
gem "recording_studio_accessible", "~> 0.71", github: "bowerbird-app/RecordingStudio_accessible",
                                              tag: "v0.71.0"
gem "recording_studio_admin", "~> 2.35", github: "bowerbird-app/RecordingStudio_admin", tag: "v2.35.0"
gem "recording_studio_logs", "~> 0.10", github: "bowerbird-app/RecordingStudio_logs", tag: "v0.10.0"
gem "recording_studio_metrics", "~> 0.12", github: "bowerbird-app/RecordingStudio_metrics", tag: "v0.12.0"
gem "recording_studio_orderable", "~> 0.13", github: "bowerbird-app/RecordingStudio_orderable", tag: "v0.13.0"
gem "recording_studio_trashable", "~> 1.4", github: "bowerbird-app/RecordingStudio_trashable",
                                            tag: "v1.4.0", require: false

gem "devise"
gem "puma"
gem "sprockets-rails"

group :development, :test do
  gem "debug"
  gem "minitest-mock"
  gem "simplecov", require: false
end

group :development do
  gem "rubocop", require: false
  gem "rubocop-rails", require: false
end
