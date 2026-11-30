# frozen_string_literal: true

require "open3"
require "rbconfig"
require "rubygems/package"
require "tmpdir"

def run!(*command, env: {})
  stdout, stderr, status = Open3.capture3(env, *command)
  $stdout.write(stdout)
  $stderr.write(stderr)
  abort "Command failed (#{status.exitstatus}): #{command.join(" ")}" unless status.success?
end

def test_gem!(package, expected_platform, abi)
  specification = package.spec
  abort "Expected #{expected_platform}, got #{specification.platform}" unless specification.platform.to_s == expected_platform
  abort "Native gem unexpectedly has an extension build hook" unless specification.extensions.empty?
  abort "Native gem does not support Ruby #{RUBY_VERSION}" unless specification.required_ruby_version.satisfied_by?(Gem::Version.new(RUBY_VERSION))

  extension = "lib/envameleon/#{abi}/envameleon.#{RbConfig::CONFIG.fetch("DLEXT")}"
  abort "Native gem is missing #{extension}" unless specification.files.include?(extension)

  Dir.mktmpdir("envameleon-native-gem-") do |gem_home|
    install_environment = {
      "CC" => File::NULL,
      "GEM_HOME" => gem_home,
      "GEM_PATH" => "",
      "MAKE" => File::NULL
    }
    run!(
      Gem.ruby, "-S", "gem", "install", "--local", "--no-document",
      "--install-dir", gem_home, package.gem.path,
      env: install_environment
    )

    installed_specification_file = Dir[File.join(gem_home, "specifications", "**", "envameleon-*.gemspec")]
    abort "Expected one installed gemspec" unless installed_specification_file.one?

    installed_specification = Gem::Specification.load(installed_specification_file.first)
    abort "Could not load installed gemspec" unless installed_specification

    run!(
      Gem.ruby,
      "-I#{File.join(installed_specification.full_gem_path, "lib")}",
      File.expand_path("../../test/test_envameleon.rb", __dir__)
    )
  end
end

gem_directory = File.expand_path(ARGV.fetch(0, "pkg"))
expected_platform = ENV.fetch("EXPECTED_PLATFORM")
abi = Gem.ruby_abi
packages = Dir[File.join(gem_directory, "*.gem")].map { |file| Gem::Package.new(file) }.group_by do |package|
  package.spec.ruby_abi if package.content_address
end

[nil, abi].each do |variant|
  matching = packages.fetch(variant, [])
  abort "Expected one #{variant || "multi-ABI"} gem, found #{matching.length}" unless matching.one?
  test_gem!(matching.first, expected_platform, abi)
end
