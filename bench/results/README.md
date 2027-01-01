# Benchmark results

Raw output of the scripts in `bench/`, as they wrote it. `"version"` in a file
is the version of the code that was measured, and is never edited.

- `load-1.0.0-*.json`: `bench/load.rb` on 1.0.0.
- `studio.json`: the Studio's baseline.

This copy leaves out the raw files of versions before 1.0. The documents still
quote numbers from them and name the files; run the script again to measure
your own machine. Each script prints its usage at the top of the file.

`test/unit/test_bench_results.rb` checks that a file named for a release series
carries a version of that series.
