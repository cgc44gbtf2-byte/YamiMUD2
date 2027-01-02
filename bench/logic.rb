# frozen_string_literal: true

# What triggers, rules and lasting timers cost (1.1.9, docs/LOGIC.md#measured):
# a step between two rooms with no trigger, with thousands elsewhere, and with
# one and ten where somebody walks; conditions of several sizes; timers that
# are kept; building the index again when a definition changes.
#
#   ruby bench/logic.rb [--out FILE]
require_relative "profiling/scenarios"
require "json"
require "etc"

out = (i = ARGV.index("--out")) ? ARGV[i + 1] : nil
ARGV.clear
rows = {}
BenchScenarios.open do |s|
  engine = s.engine
  world = engine.world
  clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
  measure = lambda do |name, times = 2000, &unit|
    (times / 10).times { unit.call }
    GC.start
    list = Array.new(times) do
      t = clock.call
      unit.call
      clock.call - t
    end.sort
    rows[name] = { "median_us" => (list[times / 2] * 1e6).round(1), "p99_us" => (list[(times * 0.99).to_i] * 1e6).round(1) }
    puts format("%-58s %9.1f us  (99 of 100 within %.1f)", name, *rows[name].values)
  end
  records = lambda do |type, recs|
    world.geography.records[type] = (world.geography.records[type] || {}).merge(recs)
    engine.world_definitions_changed
  end

  step = s.prepare("movement")
  road = s.instance_variable_get(:@road).id
  measure.call("a step, no trigger on it", &step)
  other = world.areas.values.flat_map { |a| a.rooms.keys }.reject { |id| id == road || world.room(road).exits.values.any? { |x| x.to == id } }.cycle
  records.call("trigger", (0...2000).to_h { |n| ["far#{n}", { "on" => "enter", "attach" => ["room:#{other.next}"], "when" => { "flag" => "nobody" }, "do" => [{ "tell" => "x" }] }] }) if world.areas.size > 1
  measure.call("a step, 2,000 triggers in other rooms", &step)
  records.call("trigger", { "near0" => { "on" => "enter", "attach" => ["room:#{road}"], "when" => { "stat" => "strength", "min" => 1 }, "do" => [{ "set" => { "seen" => "+1" } }] } })
  measure.call("a step, and one trigger that acts every second step", &step)
  records.call("trigger", (1...10).to_h { |n| ["near#{n}", { "on" => "enter", "attach" => ["room:#{road}"], "when" => { "stat" => "strength", "min" => 1 }, "do" => [{ "set" => { "seen" => "+1" } }] }] })
  measure.call("a step, and ten triggers that act every second step", &step)
  world.geography.records.delete("trigger")
  records.call("rule", { "friend" => { "when" => { "any" => [{ "flag" => "member" }, { "stat" => "strength", "min" => 1 }] } } })

  who = s.instance_variable_get(:@hero)
  { "a condition: one statistic" => { "stat" => "strength", "min" => 5 },
    "a condition: a rule with two parts" => { "rule" => "friend" },
    "a condition: ten parts, three deep" => { "all" => [{ "any" => [{ "flag" => "a" }, { "flag" => "b" }, { "not" => { "flag" => "c" } }] }, { "compare" => ["stat.agility", ">=", 1] }, { "compare" => ["resource.health", ">", 0] },
                                                        { "not" => { "all" => [{ "flag" => "d" }, { "flag" => "e" }] } }, { "rule" => "friend" }] } }.each do |name, c|
    measure.call(name) { engine.api.rule?(c, who) }
  end
  measure.call("a list of three actions") { engine.api.act([{ "set" => { "a" => 1 } }, { "flag" => "x" }, { "clear_flag" => "x" }], actor: who) }

  records.call("timer", (0...1000).to_h { |n| ["t#{n}", { "every" => "#{3600 + n}s", "do" => [{ "set" => { "x" => 1 } }] }] })
  engine.logic.timers.clean!
  t = clock.call
  doc = JSON.generate(engine.logic.to_doc)
  rows["writing 1,000 lasting timers"] = { "ms" => ((clock.call - t) * 1000).round(1), "kb" => (doc.bytesize / 1024.0).round }
  records.call("trigger", (0...2000).to_h { |n| ["far#{n}", { "on" => "enter", "attach" => ["room:#{other.next}"], "when" => { "flag" => "nobody" }, "do" => [{ "tell" => "x" }] }] })
  engine.logic.rebuild!
  t = clock.call
  engine.logic.rebuild!
  rows["the index of 2,000 triggers and 1,000 timers built again"] = { "ms" => ((clock.call - t) * 1000).round(1) }
  rows.each { |k, v| puts format("%-58s %9.1f ms%s", k, v["ms"], v["kb"] ? "  (#{v['kb']} KB)" : "") if v["ms"] }
end
File.write(out, JSON.pretty_generate("version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "results" => rows)) if out
