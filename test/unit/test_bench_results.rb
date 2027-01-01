# frozen_string_literal: true

require "test_helper"
require "json"

# Benchmark results say which code they measured: a file named for a
# release series ("vehicles-0.15-1000.json") must carry a version of that
# series.
class TestBenchResults < Minitest::Test
  DIR = File.join(YamiMUD::ROOT, "bench", "results")

  def test_versions_match_the_series_in_the_file_name
    files = Dir.glob(File.join(DIR, "*.json"))
    refute_empty files
    bad = files.filter_map do |f|
      name = File.basename(f)
      series = name[/-(\d+\.\d+)(?:\.\d+)?(?:-|\.json)/, 1] or next
      v = JSON.parse(File.read(f))["version"].to_s
      "#{name}: version #{v.inspect}, series #{series}" unless v.start_with?("#{series}.")
    end
    assert_empty bad
  end
end
