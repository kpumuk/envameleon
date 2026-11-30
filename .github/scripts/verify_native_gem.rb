# frozen_string_literal: true

require_relative "verify_release_gems"

directory = File.expand_path(ARGV.fetch(0, "pkg"))
expected_platform = ARGV.fetch(1)
abort "Unknown native platform: #{expected_platform}" unless ENVAMELEON_NATIVE_PLATFORMS.include?(expected_platform)

files = ENVameleon::ReleaseGems.verify!(directory, platforms: [expected_platform])
puts ENVameleon::ReleaseGems.checksums(files)
