# frozen_string_literal: true

require_relative "lib/recording_studio_embargo/version"

Gem::Specification.new do |spec|
  spec.name        = "recording_studio_embargo"
  spec.version     = RecordingStudioEmbargo::VERSION
  spec.authors     = ["Bowerbird"]
  spec.homepage    = "https://github.com/bowerbird-app/RecordingStudio_embargo"
  spec.summary     = "Time-based embargoes for Recording Studio recordings"
  spec.description = "A Recording Studio capability that stores an embargo window on a recording. " \
                     "It does not decide who can see the recording."
  spec.license     = "MIT"
  spec.required_ruby_version = ">= 3.3.0"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = "https://github.com/bowerbird-app/RecordingStudio_embargo"
  spec.metadata["changelog_uri"] = "https://github.com/bowerbird-app/RecordingStudio_embargo/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    Dir["{app,config,db,lib}/**/*", "MIT-LICENSE", "Rakefile", "README.md"].reject do |path|
      path == ".cursor" || path.start_with?(".cursor/")
    end
  end

  spec.add_dependency "flat_pack", ">= 0.1.335"
  spec.add_dependency "rails", "~> 8.1.0"
  spec.add_dependency "recording_studio", ">= 7.12", "< 8.0"

  # Admin is optional. Hosts that do not mount it never load the section.
  # The version constraint stays here. The GitHub source is in the Gemfile
  # because the gem is not published.
  spec.add_development_dependency "recording_studio_admin", ">= 2.23.0" # rubocop:disable Gemspec/DevelopmentDependencies
end
