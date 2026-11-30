# frozen_string_literal: true

require_relative "verify_release_gems"

directory = File.expand_path(ARGV.fetch(0, "pkg"))
packages = ENVameleon::ReleaseGems.package_files!(directory)
source_gem = packages.delete([ENVAMELEON_SOURCE_PLATFORM, nil])
platform_named, content_addressed = packages.keys.partition { |_, abi| abi.nil? }

[*packages.values_at(*platform_named), *packages.values_at(*content_addressed), source_gem].each do |gem_file|
  abort "Failed to publish #{gem_file}" unless system("gem", "push", gem_file)
end
