# frozen_string_literal: true

require "digest"
require "open3"
require "rubygems/package"
require "tmpdir"

require_relative "native_platforms"

module ENVameleon
  module ReleaseGems
    module_function

    PLATFORMS = [ENVAMELEON_SOURCE_PLATFORM, *ENVAMELEON_NOOP_PLATFORMS, *ENVAMELEON_NATIVE_PLATFORMS].freeze
    ELF_MACHINES = {
      "aarch64" => /\bAArch64\b/,
      "x86_64" => /\bX86-64\b/
    }.freeze

    def package_files!(directory, platforms: PLATFORMS)
      files = Dir[File.join(directory, "*.gem")].sort
      abort "No gems found in #{directory}" if files.empty?

      versions = []
      packages = files.to_h do |file|
        package = Gem::Package.new(file)
        specification = package.spec
        abort "Unexpected gem name in #{file}" unless specification.name == "envameleon"
        abi = specification.ruby_abi if package.content_address
        abort "Unexpected filename for #{file}" unless abi || File.basename(file) == specification.file_name
        versions << specification.version
        [[specification.platform.to_s, abi], file]
      end
      abort "Duplicate gem platform and ABI found" unless packages.length == files.length
      abort "Gem versions differ: #{versions.uniq.join(", ")}" unless versions.uniq.one?

      expected = platforms.flat_map do |platform|
        abis = ENVAMELEON_NATIVE_PLATFORMS.include?(platform) ? [nil, *ENVAMELEON_RUBY_API_VERSIONS] : [nil]
        abis.map { |abi| [platform, abi] }
      end
      missing = expected - packages.keys
      unexpected = packages.keys - expected
      abort "Missing gems: #{missing.inspect}; unexpected gems: #{unexpected.inspect}" unless missing.empty? && unexpected.empty?
      packages
    end

    def verify!(directory, platforms: PLATFORMS)
      packages = package_files!(directory, platforms: platforms)
      packages.each do |(platform, abi), file|
        verify_package!(file, platform, abi: abi)
      end
      packages.values
    end

    def checksums(files)
      files.map { |file| "#{Digest::SHA256.file(file).hexdigest}  #{File.basename(file)}" }.join("\n") << "\n"
    end

    def verify_package!(file, platform, abi: nil)
      package = Gem::Package.new(file)
      specification = package.spec
      abort "Unexpected gem name in #{file}" unless specification.name == "envameleon"
      abort "Unexpected filename for #{file}" unless abi || File.basename(file) == specification.file_name

      case platform
      when ENVAMELEON_SOURCE_PLATFORM
        verify_source_specification!(specification)
      when *ENVAMELEON_NOOP_PLATFORMS
        verify_noop_specification!(specification, platform)
      else
        verify_native_specification!(specification, platform, abi)
        verify_binaries!(package, platform, abi)
      end
    end

    def verify_noop_specification!(specification, platform)
      abort "No-op #{platform} gem has an extension build hook" unless specification.extensions.empty?
      abort "No-op #{platform} gem contains build sources" if specification.files.any? { |path| path.start_with?("ext/") }
      abort "No-op #{platform} gem contains repository assets" if specification.files.any? { |path| path.start_with?("assets/") }
      abort "No-op #{platform} gem is missing its implementation" unless specification.files.include?("lib/envameleon/noop.rb")
      abort "No-op #{platform} gem contains native binaries" if specification.files.any? { |path| path.match?(%r{\Alib/envameleon/\d+\.\d+/}) }
      unless specification.required_ruby_version == ENVAMELEON_RUBY_REQUIREMENT
        abort "No-op #{platform} Ruby requirement differs: #{specification.required_ruby_version}"
      end
    end

    def verify_source_specification!(specification)
      expected_extensions = ["ext/envameleon/extconf.rb"]
      abort "Source fallback gem extension hooks differ" unless specification.extensions == expected_extensions

      expected_sources = ["ext/envameleon/envameleon.c", "ext/envameleon/extconf.rb"]
      actual_sources = specification.files.grep(%r{\Aext/})
      abort "Source fallback gem build sources differ: #{actual_sources}" unless actual_sources.sort == expected_sources
      abort "Source fallback gem contains repository assets" if specification.files.any? { |path| path.start_with?("assets/") }
      abort "Source fallback gem is missing the non-Linux no-op" unless specification.files.include?("lib/envameleon/noop.rb")
      abort "Source fallback gem contains native binaries" if specification.files.any? { |path| path.match?(%r{\Alib/envameleon/\d+\.\d+/}) }
      unless specification.required_ruby_version == ENVAMELEON_RUBY_REQUIREMENT
        abort "Source fallback Ruby requirement differs: #{specification.required_ruby_version}"
      end
    end

    def verify_native_specification!(specification, platform, abi)
      abort "Native #{platform} gem has an extension build hook" unless specification.extensions.empty?
      abort "Native #{platform} gem contains build sources" if specification.files.any? { |path| path.start_with?("ext/") }
      abort "Native #{platform} gem contains non-runtime assets" if specification.files.any? { |path| path.start_with?("assets/") }
      abort "Native #{platform} gem contains the non-Linux no-op" if specification.files.include?("lib/envameleon/noop.rb")
      requirement = abi ? Gem::Requirement.new("~> #{abi}.0") : ENVAMELEON_NATIVE_RUBY_REQUIREMENT
      unless specification.required_ruby_version == requirement
        abort "Native #{platform} Ruby requirement differs: #{specification.required_ruby_version}"
      end
    end

    def verify_binaries!(package, platform, abi)
      versions = abi ? [abi] : ENVAMELEON_RUBY_API_VERSIONS
      expected = versions.map { |version| "lib/envameleon/#{version}/envameleon.so" }.sort
      declared = package.spec.files.grep(/\.so\z/).sort
      abort "Native #{platform} declares #{declared}, expected #{expected}" unless declared == expected

      Dir.mktmpdir("envameleon-verify-") do |directory|
        package.extract_files(directory)
        actual = Dir.glob("**/*.so", base: directory).sort
        abort "Native #{platform} contains #{actual}, expected #{expected}" unless actual == expected
        actual.each { |binary| verify_binary!(File.join(directory, binary), platform) }
      end
    end

    def verify_binary!(binary, platform)
      header = readelf!(binary, "-h")
      abort "Expected an ELF64 binary: #{binary}" unless header.match?(/^\s*Class:\s+ELF64\s*$/)
      unless header.match?(/^\s*Data:\s+2's complement, little endian\s*$/)
        abort "Expected a little-endian ELF binary: #{binary}"
      end

      architecture = platform.partition("-").first
      expected_machine = ELF_MACHINES.fetch(architecture)
      machine = header.lines.find { |line| line.match?(/^\s*Machine:/) }
      unless machine&.match?(expected_machine)
        abort "Wrong architecture in #{binary}: #{machine&.strip || "missing Machine header"}"
      end

      verify_elf_hardening!(binary)
    end

    def verify_elf_hardening!(binary)
      program_headers = readelf!(binary, "-W", "-l")
      stack = program_headers.lines.find { |line| line.match?(/^\s*GNU_STACK\s/) }
      abort "ELF binary has no GNU_STACK header: #{binary}" unless stack
      stack_flags = stack.split[-2]
      abort "Could not read GNU_STACK flags: #{binary}" unless stack_flags&.match?(/\A[RWE]+\z/)
      abort "ELF binary has an executable stack: #{binary}" if stack_flags.include?("E")
      abort "ELF binary has no GNU_RELRO segment: #{binary}" unless program_headers.match?(/^\s*GNU_RELRO\s/)

      dynamic_section = readelf!(binary, "-W", "-d")
      immediate_binding = dynamic_section.lines.any? do |line|
        line.match?(/\(BIND_NOW\)/) ||
          line.match?(/\(FLAGS\).*\bBIND_NOW\b/) ||
          line.match?(/\(FLAGS_1\).*\bNOW\b/)
      end
      abort "ELF binary does not use immediate binding: #{binary}" unless immediate_binding
    end

    def readelf!(binary, *arguments)
      environment = { "LC_ALL" => "C" }
      stdout, stderr, status = Open3.capture3(environment, "readelf", *arguments, "--", binary)
      return stdout if status.success?

      abort "readelf failed for #{binary}: #{stderr.strip}"
    rescue Errno::ENOENT
      abort "readelf is required to verify native gems; install binutils"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  directory = File.expand_path(ARGV.fetch(0, "pkg"))
  files = ENVameleon::ReleaseGems.verify!(directory)
  puts ENVameleon::ReleaseGems.checksums(files)
end
