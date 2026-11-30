# frozen_string_literal: true

require "rake/clean"
require "rake/extensiontask"
require "rake_compiler_dock"
require "bundler"
require "fileutils"
require "standard/rake"

require_relative ".github/scripts/native_platforms"

specification = Gem::Specification.load("envameleon.gemspec")
abort "Could not load envameleon.gemspec" unless specification

noop_specifications = ENVAMELEON_NOOP_PLATFORMS.map do |platform|
  specification.dup.tap do |noop_specification|
    noop_specification.platform = Gem::Platform.new(platform)
  end
end

source_specification = specification.dup
source_specification.platform = Gem::Platform::RUBY
source_specification.files += Dir["ext/**/*.{c,rb}"]
source_specification.extensions = ["ext/envameleon/extconf.rb"]

native_build = ENV["ENVAMELEON_NATIVE_BUILD"] == "1"

RakeCompilerDock.set_ruby_cc_version(*ENVAMELEON_RUBY_REQUIREMENTS)

unless native_build
  [*noop_specifications, source_specification].each do |portable_specification|
    Gem::PackageTask.new(portable_specification).define
  end
end

Rake::ExtensionTask.new("envameleon/envameleon", specification) do |extension|
  extension.ext_dir = "ext/envameleon"
  extension.cross_compile = true
  extension.cross_platform = ENVAMELEON_NATIVE_PLATFORMS
  extension.content_addressable = native_build
  extension.cross_compiling do |native_specification|
    if !native_build || !native_specification.ruby_abi
      native_specification.required_ruby_version = ENVAMELEON_NATIVE_RUBY_REQUIREMENT
    end
    native_specification.files.reject! do |path|
      path.start_with?("assets/", "ext/") || path == "lib/envameleon/noop.rb"
    end
  end
end

desc "Compile the extension and run the tests"
test_prerequisites = RUBY_PLATFORM.include?("linux") ? [:compile] : []
task test: test_prerequisites do
  ruby "-Ilib", "test/test_envameleon.rb"
  ruby "test/test_packaging.rb"
end

namespace :gem do
  ENVAMELEON_NATIVE_PLATFORMS.each do |platform|
    desc "Build the multi-ABI and single-ABI gems for #{platform}"
    task platform do
      image_version = RakeCompilerDock::IMAGE_VERSION
      unless image_version == ENVAMELEON_NATIVE_IMAGE_VERSION
        abort "Native image digests are pinned for image version #{ENVAMELEON_NATIVE_IMAGE_VERSION}, " \
          "but rake-compiler-dock expects #{image_version}. Update the pins in .github/scripts/native_platforms.rb."
      end
      image = "ghcr.io/rake-compiler/rake-compiler-dock-image@#{ENVAMELEON_NATIVE_IMAGE_DIGESTS.fetch(platform)}"

      bundler_version = Bundler.locked_gems.bundler_version
      checksums = File.read(Bundler.default_lockfile)[/^CHECKSUMS\r?\n(?:  [^\r\n]+\r?\n)*/]
      bundler_checksum = checksums&.[](/^  bundler \(#{Regexp.escape(bundler_version.to_s)}\) sha256=([0-9a-f]{64})\r?$/, 1)
      abort "Missing SHA-256 checksum for Bundler #{bundler_version} in Gemfile.lock" unless bundler_checksum

      gem_file = "pkg/#{specification.full_name}-#{Gem::Platform.new(platform)}.gem"
      FileUtils.rm_f(gem_file)
      FileUtils.rm_rf(gem_file.delete_suffix(".gem"))

      command = <<~SH
        set -e
        gem_tmp=$(mktemp -d)
        trap 'rm -rf "$gem_tmp"' EXIT
        rubygems_gem="$gem_tmp/rubygems-update-4.1.1.gem"
        curl --fail --silent --show-error --location --output "$rubygems_gem" https://rubygems.org/downloads/rubygems-update-4.1.1.gem
        printf '%s  %s\\n' '5e134b57c8998efdb4684da6ee30f348617196329e2ab9435a75e2b67450e9c2' "$rubygems_gem" | sha256sum --check
        gem install --local --no-document "$rubygems_gem"
        gem update --system 4.1.1 --local --no-document
        bundler_gem="$gem_tmp/bundler-#{bundler_version}.gem"
        curl --fail --silent --show-error --location --output "$bundler_gem" https://rubygems.org/downloads/bundler-#{bundler_version}.gem
        printf '%s  %s\\n' '#{bundler_checksum}' "$bundler_gem" | sha256sum --check
        gem install --local --no-document "$bundler_gem"
        bundle _#{bundler_version}_ config set --local deployment true
        bundle _#{bundler_version}_ install --local
        ENVAMELEON_NATIVE_BUILD=1 bundle _#{bundler_version}_ exec rake clean native:#{platform} gem
      SH

      RakeCompilerDock.sh(
        command,
        image: image,
        platform: platform,
        verbose: true
      )
    end
  end
end

task default: :test

CLEAN.include(
  "lib/envameleon/envameleon.bundle",
  "lib/envameleon/envameleon.dll",
  "lib/envameleon/envameleon.dylib",
  "lib/envameleon/envameleon.so",
  "tmp"
)
CLOBBER.include("pkg")
