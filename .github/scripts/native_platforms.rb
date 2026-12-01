# frozen_string_literal: true

require "rubygems"

# OCI index digests for rake-compiler-dock's MRI images.
ENVAMELEON_NATIVE_IMAGE_VERSION = "1.12.0"
ENVAMELEON_NATIVE_IMAGE_DIGESTS = {
  "aarch64-linux-gnu" => "sha256:44e791710b2c4d78c1d2fb41a70ec8c63d421518df9b5142bfb6cafffc3e075b",
  "aarch64-linux-musl" => "sha256:7a1830bb69508116e631f2b8da49c737eca88e34e1016f473989e26c8c3676c8",
  "x86_64-linux-gnu" => "sha256:2f7eabb005362054f71343bce19534a9c6f9d1ed085c66d773bb8fb67935703c",
  "x86_64-linux-musl" => "sha256:44e20f6a16bf5de961e1174d4a94f7bf1fb8c7a60f465e4329171f23abd3da77"
}.freeze
ENVAMELEON_NATIVE_PLATFORMS = ENVAMELEON_NATIVE_IMAGE_DIGESTS.keys.freeze

ENVAMELEON_NOOP_PLATFORMS = %w[
  universal-darwin
  universal-mingw
].freeze

ENVAMELEON_SOURCE_PLATFORM = Gem::Platform::RUBY.to_s
ENVAMELEON_RUBY_API_VERSIONS = %w[3.2 3.3 3.4 4.0].freeze
ENVAMELEON_NEXT_RUBY_API_VERSION = "4.1"
ENVAMELEON_RUBY_REQUIREMENTS = ENVAMELEON_RUBY_API_VERSIONS.map { |version| "~> #{version}.0" }.freeze

ENVAMELEON_RUBY_REQUIREMENT = Gem::Requirement.new(">= #{ENVAMELEON_RUBY_API_VERSIONS.first}.0")
ENVAMELEON_NATIVE_RUBY_REQUIREMENT = Gem::Requirement.new(
  ENVAMELEON_RUBY_REQUIREMENT,
  "< #{ENVAMELEON_NEXT_RUBY_API_VERSION}.0.dev"
)
