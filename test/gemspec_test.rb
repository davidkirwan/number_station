require "minitest/autorun"
require "rubygems"

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "number_station/resources"

class GemspecTest < Minitest::Test
  def setup
    root = File.expand_path("..", __dir__)
    @spec = Gem::Specification.load(File.join(root, "number_station.gemspec"))
  end

  def test_resource_path_stays_inside_the_shipped_directory
    path = NumberStation.resource_path("conf.yaml")
    assert File.file?(path)
    assert path.end_with?("/resources/conf.yaml")

    assert_raises(ArgumentError) { NumberStation.resource_path("../Makefile") }
    assert_raises(ArgumentError) { NumberStation.resource_path("/etc/passwd") }
  end

  def test_gemspec_metadata_and_file_list
    @spec.validate

    assert_equal "0.6.1", @spec.version.to_s
    assert_equal "GPL-3.0-or-later", @spec.license
    assert_equal Gem::Requirement.new(">= 3.2"), @spec.required_ruby_version
    assert_equal "https://github.com/davidkirwan/number_station", @spec.homepage
    assert_equal "true", @spec.metadata["rubygems_mfa_required"]
    assert_equal ["number_station", "number_station-mcp"], @spec.executables

    runtime = @spec.dependencies.select { |dep| dep.type == :runtime }.map(&:name)
    assert_includes runtime, "logger"
    assert_includes runtime, "mcp"
    assert_includes runtime, "puma"
    assert_includes runtime, "rack"
    assert_includes runtime, "thor"
    refute_includes @spec.dependencies.map(&:name), "bundler"

    assert_includes @spec.files, "lib/number_station/resources.rb"
    assert_includes @spec.files, "resources/conf.yaml"
    assert_includes @spec.files, "CHANGELOG.asciidoc"
    assert_includes @spec.files, "bin/number_station"
    assert_includes @spec.files, "bin/number_station-mcp"
    assert_includes @spec.files, "lib/number_station/station.rb"
    assert_includes @spec.files, "lib/number_station/mcp/server.rb"
    refute @spec.files.any? { |file| file.start_with?(".github/", "test/") }
    @spec.files.each do |file|
      assert File.file?(File.expand_path("../#{file}", __dir__)), "missing packaged file #{file}"
    end
  end
end
