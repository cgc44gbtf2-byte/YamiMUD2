# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../logic_support"

# Timers that are kept (1.1.9, docs/LOGIC.md#timers).
class TestLogicTimers < Minitest::Test
  include LogicSupport

  COUNT = ->(name) { "do: [{ condition: '#{name}_ran', scope: 'area:vale' }, { event: '#{name}' }]" }
  SRC = <<~P.freeze
    timer :pausing, every: "60s", #{COUNT["pausing"]}
    timer :resuming, every: "60s", #{COUNT["resuming"]}, downtime: "resume"
    timer :skipping, every: "60s", #{COUNT["skipping"]}, downtime: "skip"
    timer :catching, every: "60s", #{COUNT["catching"]}, downtime: "catch_up", catch_up: 3
    timer :single, after: "90s", #{COUNT["single"]}
    timer :thrice, every: "10s", times: 3, #{COUNT["thrice"]}
    timer :by_hand, every: "10s", start: "manual", #{COUNT["by_hand"]}
    timer :fuse, after: "20s", owner: "entity", start: "manual", do: [{ echo: "Bang!" }, { destroy: "subject" }]
    timer :mark, every: "10s", owner: "entity", start: "manual", do: [{ set: { marks: "+1" }, who: "subject" }]
  P

  def timers = @l.timers
  def runs(name) = timers[name]&.[]("runs").to_i

  def timer_boot(source = SRC)
    logic_boot(source)
    @engine.save_all!
  end

  # Down for so long, and up again.
  def down(seconds, hot: false)
    @engine.save_all!
    @engine.shutdown!
    @t += seconds
    full_boot(@boot_extra, {}, hot: hot)
    @m = @engine.mapping
    @l = @engine.logic
  end

  def test_they_run_count_and_end
    timer_boot
    assert_equal 6, timers.size, "those that start by themselves"
    pump(35, step: 1)
    assert_equal 3, runs("thrice")
    assert timers["thrice"]["over"]
    assert_equal 0, runs("single")
    pump(60, step: 1)
    assert_equal 1, runs("single")
    assert_equal 1, runs("pausing")
    assert_equal 3, runs("thrice")
    assert @engine.environment.condition?(rm("vale:yard"), "single_ran")
    assert_equal "over", timers.view("single")["state"]
    v = timers.view("pausing")
    assert_equal "running", v["state"]
    assert_in_delta 25, v["remaining"], 2
    assert_equal %w[does downtime every last made name next origin owner remaining runs state timer], v.keys.sort - ["times"]
  end

  def test_start_stop_suspend_and_resume
    timer_boot
    api = @engine.api
    assert_nil api.timer_state("by_hand")
    assert_equal "running", api.start_timer("by_hand")["state"]
    pump(4, step: 1)
    assert_same timers["by_hand"], (api.start_timer("by_hand") && timers["by_hand"]), "one that runs goes on"
    assert_in_delta 6, api.timer_state("by_hand")["remaining"], 1.1
    api.suspend_timer("by_hand")
    left = api.timer_state("by_hand")["remaining"]
    pump(50, step: 1)
    assert_equal 0, runs("by_hand")
    assert_equal left, api.timer_state("by_hand")["remaining"]
    api.resume_timer("by_hand")
    pump(7, step: 1)
    assert_equal 1, runs("by_hand")
    assert_nil api.stop_timer("by_hand")
    pump(30, step: 1)
    assert_nil timers["by_hand"]
    assert_raises(YamiMUD::ValidationError) { api.start_timer("nothing") }
    assert_raises(YamiMUD::ValidationError) { api.start_timer("fuse") }
    api.start_timer("by_hand", seconds: 3)
    assert_in_delta 3, api.timer_state("by_hand")["remaining"], 0.5
  end

  def test_what_happens_while_the_server_is_down
    timer_boot
    pump(20, step: 1)
    down(300)
    # 40 s were left of each, and 5 minutes have gone by
    assert_in_delta 40, timers.view("pausing")["remaining"], 2
    assert_operator timers.view("resuming")["remaining"], :<=, 1
    assert_in_delta 40, timers.view("skipping")["remaining"], 2
    pump(2)
    assert_equal [0, 1, 0, 3], %w[pausing resuming skipping catching].map { |n| runs(n) }
    assert_in_delta 40, timers.view("catching")["remaining"], 3, "then by its own beat"
    pump(41, step: 1)
    assert_equal [1, 1, 1, 4], %w[pausing resuming skipping catching].map { |n| runs(n) }
  end

  def test_no_second_one_after_restart_hot_reboot_and_reload
    timer_boot
    @engine.api.start_timer("by_hand")
    pump(5, step: 1)
    names = timers.names.sort
    2.times { |i| down(1, hot: i.odd?) }
    assert_equal names, timers.names.sort
    assert_equal names.size - 0, timers.size
    3.times { @engine.loader.reload("own") }
    assert_equal names, timers.names.sort
    assert_equal 1, @engine.scheduler.instance_variable_get(:@heap).to_a.count { |t| t.respond_to?(:name) && t.name == "timer pausing" && !t.cancelled? } if @engine.scheduler.instance_variable_defined?(:@heap)
    pump(60, step: 1)
    assert_equal 1, runs("pausing")
    down(0)
    assert_equal 1, runs("pausing"), "counts are kept"
    assert timers["thrice"]["over"], "one that is over stays over"
    pump(30, step: 1)
    assert_equal 3, runs("thrice")
  end

  def test_definitions_that_change_or_go
    timer_boot
    pump(5, step: 1)
    write = ->(src) { pack("own", src) && @engine.loader.reload("own") }
    write.(SRC.sub('timer :pausing, every: "60s"', 'timer :pausing, every: "15s"').sub(/^timer :skipping.*$/, ""))
    assert_nil timers["skipping"]
    assert_operator timers.view("pausing")["remaining"], :<=, 15
    pump(16, step: 1)
    assert_equal 1, runs("pausing")
    write.(SRC.sub("timer :pausing,", "timer :pausing, enabled: false,"))
    pump(70, step: 1)
    assert_equal 1, runs("pausing")
    assert_equal "off", timers.view("pausing")["state"]
  end

  def test_timers_of_things_go_with_them
    timer_boot
    a = @world.spawn("vale:token", into: rm("vale:yard"))
    b = @world.spawn("vale:token", into: rm("vale:yard"))
    c = walker("Aria", "vale:yard")
    @engine.api.start_timer("fuse", owner: a)
    @engine.api.start_timer("fuse", owner: b)
    @engine.api.start_timer("mark", owner: b)
    assert_equal 3, timers.names.grep(/@/).size
    @world.destroy(b)
    assert_equal ["fuse@#{a.id}"], timers.names.grep(/@/)
    down(5)
    a = @world.find(a.id)
    assert a
    assert_equal "running", timers.view("fuse@#{a.id}")["state"]
    c = full_load("Aria", "vale:yard") || c
    pump(21, step: 1)
    assert_nil @world.find(a.id)
    assert_match(/Bang!/, c.heard.join("\n"))
    assert_empty timers.names.grep(/@/)
    assert_empty timers.orphans
  end

  def test_timers_of_players_wait_for_them
    timer_boot
    c = walker("Aria", "vale:yard")
    @engine.api.start_timer("mark", owner: c)
    pump(13, step: 1)
    assert_equal 1, c["marks"]
    @engine.events.publish(:character_logout, character: c)
    @engine.save_all!
    @world.extract_character(c)
    assert_equal "away", timers.view("mark@#{c.id}")["state"]
    pump(100, step: 1)
    assert_equal 1, runs("mark@#{c.id}")
    c = full_load("Aria", "vale:yard")
    assert_equal "running", timers.view("mark@#{c.id}")["state"]
    assert_in_delta 7, timers.view("mark@#{c.id}")["remaining"], 1.5
    pump(8, step: 1)
    assert_equal 2, c["marks"]
  end

  def test_conditions_scripts_triggers_and_failures
    logic_boot(<<~P)
      action_script :count, do: [{ condition: "counted", scope: "area:vale" }, { event: "counted" }]
      timer :when_open, every: "5s", when: { exit: "vale:yard/east", state: "open" }, script: "count"
      timer(:broken, every: "5s") { |_run, _api| raise "a bug" }
      trigger :hear, on: :timer, attach: "world", who: "anyone", when: { event: { timer: "when_open" } }, do: [{ echo: "Tick.", room: "vale:yard" }]
    P
    c = walker("Aria", "vale:yard")
    pump(6, step: 1)
    refute @engine.environment.condition?(c.room, "counted")
    @engine.api.door("vale:yard/east", :open)
    pump(5, step: 1)
    assert @engine.environment.condition?(c.room, "counted")
    assert_match(/Tick\./, c.heard.join("\n"))
    pump(40, step: 1)
    assert_equal "suspended", timers.view("broken")["state"]
    assert_equal YamiMUD::Logic::Timers::FAILURES, runs("broken")
    assert_match(/failures/, timers.view("broken")["why"])
  end

  def test_at_a_time_and_areas_own
    logic_boot("timer :dawn_of_time, at: '#{Time.at(1_800_000_030).utc.iso8601}', do: [{ condition: 'dawned', scope: 'area:vale' }]\ntimer :long_ago, at: '2020-01-01T00:00:00Z', do: [{ condition: 'never', scope: 'area:vale' }]")
    records("timer", { "drip" => { "every" => "10s", "do" => [{ "condition" => "wet", "scope" => "area:vale" }] } })
    assert_equal "area:vale", timers["vale:drip"]["owner"]
    assert timers["long_ago"]["over"]
    pump(31, step: 1)
    assert_equal 1, runs("dawn_of_time")
    assert timers["dawn_of_time"]["over"]
    assert_equal 3, runs("vale:drip")
    refute @engine.environment.condition?(rm("vale:yard"), "never")
    down(0)
    assert timers["dawn_of_time"]["over"]
    area("vale").records["timer"].delete("drip")
    @engine.world_definitions_changed
    assert_nil timers["vale:drip"]
  end

  def test_nothing_is_saved_but_plain_data
    timer_boot
    @engine.save_all!
    doc = @engine.store.read_json("logic/state.json")
    assert_equal %w[at format n off timers], doc.keys.sort
    doc["timers"].each_value { |t| assert(t.values.all? { |v| v.is_a?(String) || v.is_a?(Numeric) || v == true }, t.inspect) }
  end
end
