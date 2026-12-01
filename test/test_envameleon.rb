# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "test/unit"
require "tmpdir"

class ENVameleonTest < Test::Unit::TestCase
  INITIAL_ENVIRONMENT = ENV.to_h
  INITIAL_PROC_DATA = if RUBY_PLATFORM.include?("linux")
    File.binread("/proc/self/environ")
  end

  require "envameleon"

  def setup
    @environment = INITIAL_ENVIRONMENT
    @proc_data = INITIAL_PROC_DATA

    assert_not_empty(@proc_data) if @proc_data
  end

  def test_require
    require "envameleon"

    assert_respond_to(ENV, :scrub_proc_data)
    assert_respond_to(ENV, :mask_proc_data)
    assert_respond_to(ENV, :drop_proc_data)
    assert_equal(@environment, ENV.to_h)
    assert_equal(@proc_data, File.binread("/proc/self/environ")) if @proc_data
  end

  def test_methods_are_no_ops_without_linux
    omit("Linux behavior is covered by the fork tests") if RUBY_PLATFORM.include?("linux")

    assert_nil(ENV.mask_proc_data)
    assert_nil(ENV.scrub_proc_data)
    assert_nil(ENV.drop_proc_data)
    assert_equal(@environment, ENV.to_h)
  end

  def test_mask_proc_data_survives_fork
    proc_data = fork_after(:mask_proc_data)

    assert_equal(mask(@proc_data), proc_data) if proc_data
  end

  def test_scrub_proc_data_survives_fork
    proc_data = fork_after(:scrub_proc_data)

    assert_equal(scrub(@proc_data), proc_data) if proc_data
  end

  def test_drop_proc_data_survives_fork
    proc_data = fork_after(:drop_proc_data, privileged: true)

    assert_empty(proc_data) if proc_data
  end

  def test_mask_proc_data_with_newline_in_process_name
    omit("Linux behavior only") unless @proc_data

    proc_data = fork_after(:mask_proc_data, process_name: "bad\nname")

    assert_equal(mask(@proc_data), proc_data)
  end

  def test_scrub_proc_data_with_newline_in_process_name
    omit("Linux behavior only") unless @proc_data

    proc_data = fork_after(:scrub_proc_data, process_name: "bad\nname")

    assert_equal(scrub(@proc_data), proc_data)
  end

  def test_drop_proc_data_with_newline_in_process_name
    omit("Linux behavior only") unless @proc_data

    proc_data = fork_after(:drop_proc_data, privileged: true, process_name: "bad\nname")

    assert_empty(proc_data)
  end

  data("mask" => "mask_proc_data", "scrub" => "scrub_proc_data", "drop" => "drop_proc_data")
  def test_startup_library_path_survives(method)
    omit("Linux behavior only") unless @proc_data

    extension = $LOADED_FEATURES.find { |path| path.end_with?("/envameleon.#{RbConfig::CONFIG.fetch("DLEXT")}") }
    Dir.mktmpdir("envameleon-library-path-") do |directory|
      directory = File.realpath(directory)
      library = File.join(directory, "libenvameleon_loader_test.so")
      # Reuse the built extension so the native gem tests need no compiler.
      FileUtils.cp(extension, library)

      # Do not preload Bundler: Fiddle can be a bundled gem, not a default gem.
      stdout, stderr, status = Open3.capture3(
        {"LD_LIBRARY_PATH" => directory, "RUBYOPT" => nil},
        RbConfig.ruby, "-r", extension, "-r", "fiddle", "-e", <<~'RUBY', method, library
          method, library = ARGV
          startup_entry = "LD_LIBRARY_PATH=#{ENV.delete("LD_LIBRARY_PATH")}".b
          begin
            ENV.public_send(method)
          rescue Errno::EPERM
            raise unless method == "drop_proc_data"
            exit 77
          end

          handle = Fiddle.dlopen(File.basename(library))
          abort "did not load #{library}" unless File.foreach("/proc/self/maps").any? { |line| line.split(nil, 6)[5]&.chomp == library }
          handle.close
          puts File.binread("/proc/self/environ").split("\0").include?(startup_entry)
        RUBY
      )

      omit("CAP_SYS_RESOURCE is required") if status.exitstatus == 77
      assert_predicate(status, :success?, stderr)
      assert_equal((method != "drop_proc_data").to_s, stdout.chomp)
    end
  end

  private

  def fork_after(method, privileged: false, process_name: nil)
    omit("fork is not supported") unless Process.respond_to?(:fork)

    reader, writer = IO.pipe
    worker = fork do
      reader.close
      begin
        File.binwrite("/proc/self/comm", process_name) if process_name
        result = ENV.public_send(method)
        child = fork do
          proc_data = File.binread("/proc/self/environ") if @proc_data
          Marshal.dump([:ok, result, ENV.to_h, proc_data], writer)
          writer.close
          exit! 0
        end
        writer.close
        _, status = Process.wait2(child)
        exit! status.exitstatus
      rescue => error
        Marshal.dump([:error, error.class.name, error.message], writer)
        writer.close
        exit! 1
      end
    end
    writer.close
    payload = Marshal.load(reader)
    reader.close
    _, status = Process.wait2(worker)

    if payload.first == :error
      omit("CAP_SYS_RESOURCE is required") if privileged && payload[1] == "Errno::EPERM"
      flunk("#{method} failed with #{payload[1]}: #{payload[2]}")
    end

    assert_predicate(status, :success?)
    assert_nil(payload[1])
    assert_equal(@environment, payload[2])
    payload[3]
  end

  def mask(contents)
    contents.split("\0", -1).map do |entry|
      name, separator, value = entry.partition("=")
      next entry if name == "LD_LIBRARY_PATH" || separator.empty? || value.bytesize < 3

      "#{name}=#{value.byteslice(0)}#{"*".b * (value.bytesize - 2)}#{value.byteslice(-1)}"
    end
      .join("\0")
  end

  def scrub(contents)
    contents.split("\0", -1).map { |entry| entry.start_with?("LD_LIBRARY_PATH=") ? entry : "\0".b * entry.bytesize }.join("\0")
  end
end
