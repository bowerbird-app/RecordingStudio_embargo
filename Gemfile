# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in recording_studio_embargo.gemspec
gemspec

# recording_studio is not published to RubyGems; resolve the gemspec pin from GitHub.
gem "flat_pack", "~> 0.2", github: "bowerbird-app/flatpack", tag: "v0.2.0"
gem "recording_studio", "~> 7.12", github: "bowerbird-app/RecordingStudio", tag: "v7.12.0"
gem "view_component", "4.19.0"

# recording_studio_admin is not published to RubyGems. The gemspec development
# dependency resolves from this pin. Logs, Accessible, Trashable, and Metrics
# are Admin's unpublished dependencies.
gem "recording_studio_accessible", ">= 0.43.1", "< 2.0", github: "bowerbird-app/RecordingStudio_accessible",
                                                         tag: "v0.55.0"
gem "recording_studio_admin", ">= 2.23.0", github: "bowerbird-app/RecordingStudio_admin", tag: "v2.23.0"
gem "recording_studio_logs", ">= 0.4.1", "< 2.0", github: "bowerbird-app/RecordingStudio_logs", tag: "v0.9.0"
gem "recording_studio_metrics", ">= 0.9.0", "< 1.0", github: "bowerbird-app/RecordingStudio_metrics", tag: "v0.9.2"
gem "recording_studio_trashable", ">= 0.16.1", "< 2.0", github: "bowerbird-app/RecordingStudio_trashable",
                                                        tag: "v1.2.3", require: false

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
