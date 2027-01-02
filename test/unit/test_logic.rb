# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../logic_support"

# Rules, triggers and scripts of actions (1.1.9, docs/LOGIC.md).
class TestLogic < Minitest::Test
  include LogicSupport

  # -- conditions -------------------------------------------------------------------------------------

  def test_conditions_and_or_not_nested_and_compared
    logic_boot
    c = walker("Aria", "vale:yard")
    c.set_flag("member")
    c["visits"] = 3
    assert holds?(c, { "all" => [{ "flag" => "member" }, { "compare" => ["prop.visits", ">=", 3] }] })
    refute holds?(c, { "all" => [{ "flag" => "member" }, { "compare" => ["prop.visits", ">", 3] }] })
    assert holds?(c, { "any" => [{ "flag" => "stranger" }, { "not" => { "flag" => "stranger" } }] })
    assert holds?(c, { "not" => { "any" => [{ "flag" => "stranger" }, { "all" => [{ "flag" => "member" }, { "flag" => "stranger" }] }] } })
    assert holds?(c, { "compare" => ["room.id", "in", ["vale:yard", "vale:hall"]] })
    assert holds?(c, { "compare" => ["room.area", "==", "vale"] })
    assert holds?(c, { "compare" => ["room.area", "!=", "mill"] })
    refute holds?(c, { "compare" => ["room.id", "not_in", ["vale:yard"]] })
    assert holds?(c, { "always" => true })
    refute holds?(c, { "always" => false })
    assert holds?(c, { "in" => "area:vale" })
    refute holds?(c, { "in" => "room:vale:hall" })
    ok, why = @engine.api.rule_check({ "flag" => "stranger" }, c)
    refute ok
    assert_match(/stranger/, why)
  end

  def test_conditions_about_things_money_places_and_time
    logic_boot
    c = walker("Aria", "vale:yard")
    refute holds?(c, { "has" => "vale:token" })
    @world.spawn("vale:token", into: c)
    assert holds?(c, { "has" => "vale:token" })
    refute holds?(c, { "has" => "vale:token", "min" => 2 })
    refute holds?(c, { "money" => { "crowns" => 1 } })
    @eco.issue(to: c, cur: "crowns", amount: 10, source: "test")
    assert holds?(c, { "money" => { "crowns" => 10 } })
    refute holds?(c, { "money" => { "crowns" => 11 } })
    assert holds?(c, { "exit" => "vale:yard/east", "state" => "closed" }), "a way's state"
    refute holds?(c, { "place" => "flooded" })
    @engine.environment.set_condition("room:vale:yard", "flooded", true)
    assert holds?(c, { "place" => "flooded" })
    assert holds?(c, { "stat" => "strength", "min" => 1 }), "the old conditions still hold"
    assert holds?(c, { "compare" => ["stat.strength", ">=", 1] })
    assert holds?(c, { "compare" => ["resource.health", ">", 0] })
    assert holds?(c, { "chance" => 100 })
  end

  def test_a_rule_is_used_wherever_conditions_are
    logic_boot(<<~P)
      rule :guest, when: { any: [{ flag: "member" }, { has: "vale:token" }] }, why: "being a guest"
      rule :welcome, when: { all: [{ rule: "guest" }, { not: { flag: "banned" } }] }
    P
    c = walker("Aria", "vale:yard")
    ok, why = YamiMUD::Gear::Conditions.check(@engine, c, { "rule" => "welcome" })
    refute ok
    assert_match(/being a guest/, why)
    @world.spawn("vale:token", into: c)
    assert YamiMUD::Gear::Conditions.check(@engine, c, { "rule" => "welcome" })[0]
    c.set_flag("banned")
    refute YamiMUD::Gear::Conditions.check(@engine, c, { "rule" => "welcome" })[0]
    refute holds?(c, "nothing_like_it"), "a rule that is not there does not hold"
    tree = YamiMUD::Gear::Conditions.explain(@engine, c, { "rule" => "welcome" })
    assert_equal false, tree.first["met"]
    parts = tree.first["parts"].first["parts"]
    assert_equal([true, false], parts.map { |x| x["met"] })
  end

  def test_no_ruby_is_ever_evaluated_and_bad_conditions_are_refused
    logic_boot
    c = walker("Aria", "vale:yard")
    ["`id`", "File.read('/etc/passwd')", "\#{exit}", "engine.shutdown!", "prop.__send__"].each do |x|
      cond = { "compare" => [x, "==", 1] }
      begin
        refute holds?(c, cond), x
      rescue YamiMUD::ValidationError
        pass
      end
    end
    v = YamiMUD::Gear::Conditions.method(:validate!)
    [{ "compare" => ["level", ">=", 1] }, { "compare" => ["stat.agility", "~", 1] }, { "compare" => ["stat.agility"] }, { "all" => {} }, { "all" => [] }, { "min" => 3 }, "flag", 7,
     { "compare" => ["stat.agility", "in", 4] }, { "indoors" => "maybe" }].each do |bad|
      assert_raises(YamiMUD::ValidationError, bad.inspect) { v.call(bad) }
    end
    deep = { "flag" => "x" }
    40.times { deep = { "not" => deep } }
    assert_raises(YamiMUD::ValidationError) { v.call(deep) }
    refute holds?(c, deep), "one that is nested without end does not hold, and ends"
  end

  # -- triggers ---------------------------------------------------------------------------------------

  def test_a_trigger_of_a_room_an_exit_and_an_area
    logic_boot(<<~P)
      trigger :bell, on: :enter, attach: "room:vale:hall", do: [{ echo: "A bell rings for %{actor}." }]
      trigger :gate, on: :before_move, attach: "exit:vale:yard/north", when: { flag: "member" }, refuse: true, failure: "The gate stays shut for you.", failure_others: "%{actor} rattles at the gate."
      trigger :steps, on: :leave, attach: "area:vale", do: [{ set: { steps: "+1" } }]
    P
    c = walker("Aria", "vale:lane")
    o = walker("Bo", "vale:yard")
    type(c, "north")
    assert_equal "vale:yard", c.room.id
    o.session.lines.clear
    assert_match(/The gate stays shut for you\./, type(c, "north"))
    assert_equal "vale:yard", c.room.id
    assert_match(/Aria rattles at the gate/, o.session.text)
    assert_equal "refused", result_of("gate")
    c.set_flag("member")
    assert_match(/A bell rings for Aria\./, type(c, "north"))
    assert_equal "vale:hall", c.room.id
    assert_equal 2, c["steps"]
    assert_empty @l.defs.problems
  end

  def test_triggers_of_things_npcs_and_every_player
    logic_boot(<<~P)
      trigger :gift, on: :talk, attach: "npc:vale:guard", do: [{ say: "Here, %{actor}." }, { give: "vale:token" }], once: true
      trigger :heavy, on: :before_get, attach: "item:vale:key", when: { flag: "strong" }, refuse: true, failure: "It is too heavy."
      trigger :got, on: :spawn, attach: "item:vale:token", who: "anyone", do: [{ condition: "warm" }]
      trigger :cry, on: :login, attach: "player:*", do: [{ flag: "seen" }]
    P
    guard = @world.spawn("vale:guard", into: rm("vale:yard"))
    c = walker("Aria", "vale:yard")
    assert c.flag?("seen")
    type(c, "talk guard")
    assert_match(/Here, Aria\./, c.heard.join("\n"))
    assert @engine.environment.condition?(rm("vale:yard"), "warm"), "what a trigger does sets off others"
    assert_equal 1, carried(c, "vale:token")
    type(c, "talk guard")
    assert_equal 1, carried(c, "vale:token"), "once for each"
    assert_equal "limit", result_of("gift")
    o = walker("Bo", "vale:yard")
    type(o, "talk guard")
    assert_equal 1, carried(o, "vale:token")
    key = @world.spawn("vale:key", into: rm("vale:yard"))
    assert_match(/It is too heavy\./, type(c, "get key"))
    assert_same rm("vale:yard"), key.location
    c.set_flag("strong")
    type(c, "get key")
    assert_same c, key.location
    assert guard.world
  end

  def test_those_who_are_there_see_it
    logic_boot(<<~P)
      trigger :greet, on: :enter, attach: "npc:vale:guard", do: [{ say: "Halt, %{actor}." }, { set: { seen: "+1" }, who: "subject" }]
      trigger :clink, on: :say, do: [{ echo: "%{subject} clinks.", room: "vale:yard" }]
    P
    g = @world.spawn("vale:guard", into: rm("vale:yard"))
    token = @world.spawn("vale:token", into: rm("vale:yard"))
    @l.hang(token, "clink")
    c = walker("Aria", "vale:lane")
    type(c, "north")
    assert_match(/Halt, Aria\./, c.heard.join("\n"))
    assert_equal 1, g["seen"]
    assert_match(/clinks/, type(c, "say hello"))
    other = @world.spawn("vale:guard", into: rm("vale:lane"))
    @world.move_actor(other, rm("vale:yard"))
    assert_equal 1, g["seen"], "players only, unless it says otherwise"
    type(c, "north")
    refute_match(/clinks/, type(c, "say hello"))
  end

  # The examples of docs/LOGIC.md are definitions that load, and the records
  # are records.
  def test_the_examples_in_the_document
    text = File.read(File.join(YamiMUD::ROOT, "docs", "LOGIC.md"), encoding: "utf-8")
    ruby = text.scan(/^```ruby\n(.*?)^```/m).flatten
    assert_operator ruby.size, :>=, 5
    logic_boot(ruby.join("\n"))
    errors = YamiMUD::Logic::Checker.new(@engine).packs.select { |s, m| s == "error" && m.start_with?("pack:own") }
    assert_empty errors
    %w[porch_bell mill_gate porter counter lever].each { |id| assert @l.defs.get("trigger", id), id }
    json = text.scan(/^```json\n(.*?)^```/m).flatten.map { |j| JSON.parse(j) }
    json.select { |j| j.is_a?(Hash) && j["trigger"].is_a?(Hash) }.each { |j| j["trigger"].each { |_, r| YamiMUD::Logic.check_record("trigger", r) } }
    json.grep(Array).each { |list| YamiMUD::Logic::Actions.validate!(list) }
    json.select { |j| j.is_a?(Hash) && j.key?("all") }.each { |c| assert YamiMUD::Gear::Conditions.validate!(c) }
    text.scan(/`(\{"[^`]*\})`/).flatten.each { |c| j = JSON.parse(c) and (YamiMUD::Logic::Actions.verb(j) || j.key?("confetti") ? next : assert(YamiMUD::Gear::Conditions.validate!(j), c)) }
  end

  # So are examples/logic_dsl.rb and the file beside it.
  def test_the_example_files
    source = File.read(File.join(YamiMUD::ROOT, "examples", "logic_dsl.rb"), encoding: "utf-8")
    logic_boot(source)
    assert_empty(YamiMUD::Logic::Checker.new(@engine).packs.select { |s, m| s == "error" || m.include?("no condition is called") })
    quay = make("harbor:quay", [9, 9, 0])
    join("harbor:quay", "north", "vale:yard")
    c = walker("Aria", "vale:lane")
    @engine.exchange.then do |_x|
      doc = YamiMUD::Exchange::Bundle.parse(File.read(File.join(YamiMUD::ROOT, "examples", "harbor_records.yaml"), encoding: "utf-8"))
      importer = YamiMUD::Exchange::Importer.new(@engine)
      plan = importer.plan(doc)
      assert_empty plan.errors
      importer.apply!(plan, by: "Aria")
    end
    @world.move_actor(c, rm("harbor:quay"))
    assert_match(/A ship's bell rings/, c.heard.join("\n"))
    assert_equal 1, c["harbor_visits"]
    assert_equal "area:harbor", @l.timers["harbor:fog"]["owner"]
    @engine.api.act([{ "fireworks" => "green" }], actor: c)
    assert_match(/green stars/, c.heard.join("\n"))
    assert quay
  end

  # What a builder is told before players find out.
  def test_names_that_lead_nowhere
    logic_boot(<<~P)
      trigger :lost, on: :enter, do: [{ echo: "Never." }]
      trigger :odd, on: :enter, attach: "world", when: { any: [{ luckk: 3 }, { quest: "no_such" }, { mechanism: "vale:token", state: "on", room: "vale:yard" }] }, do: [{ if: { rule: "gone" }, then: [{ echo: "x" }] }]
    P
    found = YamiMUD::Logic::Checker.new(@engine).packs.select { |_, m| m.start_with?("pack:own") }
    assert_equal ["note", "pack:own trigger lost: it is at no place (attach), and no room or prototype names it; for everywhere write attach: world"], found.find { |s, _| s == "note" }
    said = found.select { |s, _| s == "warning" }.map { |_, m| m.delete_prefix("pack:own trigger odd: ") }.sort
    assert_equal ["no condition is called 'luckk': it never holds", "there is no quest no_such", "there is no rule gone"], said
    refute holds?(walker("Aria", "vale:yard"), { "luckk" => 3 })
    rm("vale:yard")["triggers"] = ["lost"]
    assert_empty YamiMUD::Logic::Checker.new(@engine).packs.select { |s, m| s == "note" && m.start_with?("pack:own") }
  end

  def test_conditions_that_contradict_themselves
    con = YamiMUD::Gear::Conditions.method(:conflicts)
    { { "all" => [{ "flag" => "x" }, { "not" => { "flag" => "x" } }] } => /asked for and ruled out/,
      { "stat" => "strength", "min" => 30, "max" => 20 } => /stat strength cannot be 30 or more and 20 or less/,
      [{ "compare" => ["time.hour", ">=", 20] }, { "compare" => ["time.hour", "<", 6] }] => /time hour cannot be/,
      { "all" => [{ "season" => "winter" }, { "all" => [{ "season" => %w[summer spring] }] }] } => /season cannot be/,
      { "any" => [{ "flag" => "a" }, { "all" => [{ "flag" => "x" }, { "not" => { "flag" => "x" } }] }] } => /ruled out/ }.each { |c, re| assert_match(re, con.(c).join("; "), c.inspect) }
    [nil, true, { "flag" => "x" }, { "any" => [{ "flag" => "x" }, { "not" => { "flag" => "x" } }] }, { "stat" => "strength", "min" => 10, "max" => 20 },
     { "any" => [{ "season" => "winter" }, { "season" => "summer" }] }, { "all" => [{ "stat" => "strength", "min" => 30 }, { "stat" => "agility", "max" => 20 }] },
     { "target" => { "flag" => "x" }, "not" => { "flag" => "x" } }].each { |c| assert_empty con.(c), c.inspect }
  end

  # "state" and "room" say more about the mechanism; alone, or of something
  # else, a room asks nothing.
  def test_a_mechanism_in_another_room
    logic_boot
    proto("vale:lever", "item", "name" => "a lever", "keywords" => %w[lever], "mechanism" => { "states" => %w[up down], "initial" => "up", "actions" => { "pull" => { "from" => ["up"], "to" => "down" } } })
    @world.spawn("vale:lever", into: rm("vale:shed"))
    c = walker("Aria", "vale:yard")
    up = { "mechanism" => "vale:lever", "state" => "up", "room" => "vale:shed" }
    assert holds?(c, up)
    refute holds?(c, up.merge("state" => "down"))
    refute holds?(c, up.except("room")), "there is none here"
    refute holds?(c, { "has" => "vale:token", "room" => "vale:shed" })
    assert_raises(ValidationError) { YamiMUD::Gear::Conditions.validate!({ "state" => "up" }) }
    assert_equal 1, YamiMUD::Gear::Conditions.explain(@engine, c, up, room: c.room).size
  end

  def test_things_name_triggers_themselves
    logic_boot(<<~P)
      trigger :hum, on: :examine, do: [{ tell: "%{target} hums softly." }]
    P
    proto("vale:orb", "item", "name" => "a glass orb", "keywords" => %w[orb], "props" => { "triggers" => ["hum"] })
    c = walker("Aria", "vale:yard")
    @world.spawn("vale:orb", into: rm("vale:yard"))
    lamp = @world.spawn("vale:token", into: rm("vale:yard"))
    assert_match(/glass orb hums softly/, type(c, "examine orb"))
    refute_match(/hums/, type(c, "examine token"))
    @l.hang(lamp, "hum")
    assert_match(/brass token hums softly/, type(c, "examine token"))
    assert_raises(YamiMUD::ValidationError) { @l.hang(lamp, "hum") }
    @l.unhang(lamp, "hum")
    refute_match(/hums/, type(c, "examine token"))
  end

  def test_priority_cooldown_limit_chance_and_switching_off
    logic_boot(<<~P)
      trigger :second, on: :enter, attach: "room:vale:hall", do: [{ tell: "two" }], priority: 1
      trigger :first, on: :enter, attach: "room:vale:hall", do: [{ tell: "one" }], priority: 5
      trigger :rest, on: :say, attach: "room:vale:yard", do: [{ tell: "said" }], cooldown: 10
      trigger :rest_all, on: :say, attach: "room:vale:yard", do: [{ tell: "said by any" }], cooldown: 100, cooldown_for: "all"
      trigger :twice, on: :say, attach: "room:vale:yard", do: [{ tell: "counted" }], limit: 2, limit_for: "all"
      trigger :never, on: :say, attach: "room:vale:yard", do: [{ tell: "never" }], chance: 0
      trigger :off, on: :say, attach: "room:vale:yard", do: [{ tell: "off" }], enabled: false
    P
    c = walker("Aria", "vale:yard")
    o = walker("Bo", "vale:yard")
    text = type(c, "say hello")
    assert_match(/^said$/, text)
    assert_match(/counted/, text)
    refute_match(/never|^off$/, text)
    refute_match(/^said$/, type(c, "say hello"))
    o_text = type(o, "say hello")
    assert_match(/^said$/, o_text, "a cooldown of their own")
    refute_match(/said by any|counted/, o_text, "a cooldown and a limit of all")
    pump(11, step: 1)
    assert_match(/^said$/, type(c, "say hello"))
    text = type(c, "north")
    assert_operator text.index("one"), :<, text.index("two")
    @l.switch!(@l.trigger("first"), false, by: "test")
    type(c, "south")
    refute_match(/one/, type(c, "north"))
    @l.switch!(@l.trigger("first"), true)
    type(c, "south")
    assert_match(/one/, type(c, "north"))
  end

  def test_who_it_is_for_and_custom_events
    logic_boot(<<~P)
      trigger :folk, on: :enter, attach: "room:vale:hall", do: [{ set: { came: "+1" } }]
      trigger :beasts, on: :enter, attach: "room:vale:hall", who: "npcs", do: [{ set: { came: "+1" } }]
      trigger :alarm, on: "custom:alarm", attach: "area:vale", do: [{ echo: "Alarm: %{event.level}!", room: "vale:hall" }]
      trigger :ring, on: :say, attach: "room:vale:yard", when: { event: { text: "fire" } }, do: [{ event: "alarm", data: { level: 3 } }]
    P
    c = walker("Aria", "vale:yard")
    g = @world.spawn("vale:guard", into: rm("vale:yard"))
    @world.move_actor(g, rm("vale:hall"))
    assert_equal 1, g["came"]
    o = walker("Bo", "vale:hall")
    type(c, "say Fire!")
    assert_match(/Alarm: 3!/, o.heard.join("\n"))
    o.session.lines.clear
    @engine.api.publish_event("alarm", { level: 5 }, room: rm("vale:lane"))
    assert_match(/Alarm: 5!/, o.heard.join("\n"))
  end

  def test_everything_or_nothing
    logic_boot(<<~P)
      trigger :deal, on: :say, attach: "room:vale:yard", when: { event: { text: "deal" } }, failure: "No deal.",
              do: [{ take: "vale:token" }, { money: { crowns: 20 } }, { flag: "dealt" }, { give: "vale:key", when: { flag: "lucky" } }, { door: "vale:yard/east", do: "open" }, { money: { crowns: -500 } }]
    P
    c = walker("Aria", "vale:yard")
    @world.spawn("vale:token", into: c)
    assert_match(/No deal\./, type(c, "say deal"))
    assert_equal 1, carried(c, "vale:token")
    assert_equal 0, c.balance("crowns")
    refute c.flag?("dealt")
    assert rm("vale:yard").get_exit("east").closed?
    assert_equal "undone", result_of("deal")
    assert_match(/cannot pay/, @l.tracer.recent(name: "deal").first.why)
    @eco.issue(to: c, cur: "crowns", amount: 1000, source: "test")
    type(c, "say deal")
    assert_equal 0, carried(c, "vale:token")
    assert_equal 520, c.balance("crowns")
    assert c.flag?("dealt")
    refute rm("vale:yard").get_exit("east").closed?
    refute rm("vale:shed").get_exit("west").closed?, "both sides"
  end

  def test_an_action_that_fails_late_takes_back_what_came_before
    logic_boot(<<~P)
      trigger_action(:explode) { |_run, _value, _api| raise YamiMUD::ValidationError, "no fuse" }
      trigger_action(:crash) { |_run, _value, _api| raise "a bug" }
      trigger :a, on: :say, attach: "room:vale:yard", when: { event: { text: "one" } }, do: [{ money: { crowns: 20 } }, { give: "vale:key" }, { flag: "x" }, { set: { n: 1 } }, { resource: "stamina", add: -1 }, { condition: "smoke" }, { tell: "done" }, { explode: true }]
      trigger :b, on: :say, attach: "room:vale:yard", when: { event: { text: "two" } }, do: [{ money: { crowns: 20 } }, { give: "vale:key" }, { crash: true }]
    P
    c = walker("Aria", "vale:yard")
    before = @rpg.resource_value(c, :stamina)
    count = @world.entity_count
    text = type(c, "say one")
    refute_match(/done/, text, "nobody is told of what is taken back")
    assert_equal [0, 0, false, nil], [c.balance("crowns"), carried(c, "vale:key"), c.flag?("x"), c["n"]]
    assert_in_delta before, @rpg.resource_value(c, :stamina), 0.01
    assert_empty @engine.environment.conditions(rm("vale:yard"))
    type(c, "say two")
    assert_equal [0, 0], [c.balance("crowns"), carried(c, "vale:key")]
    assert_equal "error", result_of("b")
    assert_equal count, @world.entity_count
    assert_empty @world.integrity_report
  end

  def test_a_trigger_that_keeps_failing_is_switched_off
    logic_boot(<<~P)
      trigger(:bug, on: :say, attach: "room:vale:yard") { |_run, _api| raise "a bug" }
      trigger :fine, on: :say, attach: "room:vale:yard", do: [{ tell: "fine" }]
    P
    c = walker("Aria", "vale:yard")
    YamiMUD::Logic::System::BREAKER.times { assert_match(/fine/, type(c, "say hello"), "the others go on") }
    assert @l.off?("bug")
    type(c, "say hello")
    assert_equal YamiMUD::Logic::System::BREAKER, @l.tracer.count("bug").errors
  end

  def test_triggers_cannot_run_in_circles
    logic_boot(<<~P)
      trigger :ping, on: "custom:ping", attach: "world", who: "anyone", do: [{ set: { pings: "+1" } }, { event: "pong" }]
      trigger :pong, on: "custom:pong", attach: "world", who: "anyone", do: [{ event: "ping" }]
      trigger :talky, on: :say, attach: "room:vale:yard", who: "anyone", do: [{ say: "Yes?", who: "target" }]
      trigger :bag, on: :spawn, attach: "item:vale:token", who: "anyone", do: [{ spawn: "vale:token", limit: 100 }]
      trigger :many, on: :say, attach: "room:vale:lane", do: [{ script: "flood" }]
      action_script :flood, do: #{(1..50).map { { "if" => { "always" => true }, "then" => [{ "set" => { "flooded" => "+1" } }] * 5 } }.inspect}
    P
    c = walker("Aria", "vale:yard")
    @engine.api.publish_event("ping", {}, actor: c, room: c.room)
    assert_operator c["pings"], :<=, YamiMUD::Logic::System::MAX_DEPTH
    @world.spawn("vale:token", into: c)
    assert_operator @engine.api.things_in(c.room, proto: "vale:token").size, :<=, YamiMUD::Logic::System::MAX_DEPTH + 1
    o = walker("Bo", "vale:lane")
    type(o, "say go")
    assert_nil o["flooded"], "more actions than one event may have: none of them"
    assert_match(/more than 200 actions/, @l.tracer.recent(name: "many").first.why)
    assert_empty MappingSupport::ERRORS
  end

  def test_rules_and_scripts_that_lead_to_themselves_are_reported
    logic_boot(<<~P)
      rule :a, when: { rule: "b" }
      rule :b, when: { not: { rule: "a" } }
      action_script :x, do: [{ script: "y" }]
      action_script :y, do: [{ flag: "never" }, { script: "x" }]
    P
    c = walker("Aria", "vale:yard")
    assert_equal 4, @l.defs.problems.grep(/leads back to itself/).size
    refute_nil holds?(c, "a"), "it ends"
    assert_raises(YamiMUD::ValidationError) { @engine.api.run_script("x", actor: c) }
    refute c.flag?("never")
  end

  def test_rewards_are_not_had_twice_across_a_restart
    src = <<~P
      trigger :prize, on: :say, attach: "room:vale:yard", once: true, do: [{ money: { crowns: 5 } }]
      trigger :first_one, on: :say, attach: "room:vale:yard", limit: 1, limit_for: "all", do: [{ money: { crowns: 100 } }]
    P
    logic_boot(src)
    c = walker("Aria", "vale:yard")
    type(c, "say hello")
    assert_equal 105, c.balance("crowns")
    restart_logic
    c = full_load("Aria", "vale:yard")
    @engine.dispatcher.dispatch(c.session, "say hello")
    assert_equal 105, c.balance("crowns")
    o = walker("Bo", "vale:yard")
    @engine.dispatcher.dispatch(o.session, "say hello")
    assert_equal 5, o.balance("crowns")
    restart_logic(hot: true)
    c = full_load("Aria", "vale:yard")
    @engine.dispatcher.dispatch(c.session, "say hello")
    assert_equal 105, c.balance("crowns")
  end

  # -- actions ----------------------------------------------------------------------------------------

  def test_actions_of_people
    logic_boot
    api = @engine.api
    c = walker("Aria", "vale:yard")
    prepare!(c)
    top = @rpg.resource_value(c, :health)
    api.hurt(c, 30, text: "Ow.")
    assert_in_delta top - 30, @rpg.resource_value(c, :health), 0.5
    api.heal(c, 10)
    assert_in_delta top - 20, @rpg.resource_value(c, :health), 0.5
    st = @rpg.resource_value(c, :stamina)
    api.change_resource(c, :stamina, -2)
    assert_in_delta st - 2, @rpg.resource_value(c, :stamina), 0.5
    assert_raises(YamiMUD::ValidationError) { api.change_resource(c, :stamina, -100_000) }
    assert_raises(YamiMUD::ValidationError) { api.change_resource(c, :nothing, 1) }
    state = @c.defs.all(:state).keys.first
    api.apply_state(c, state, seconds: 30)
    assert @c.has_state?(c, state)
    api.clear_state(c, state)
    refute @c.has_state?(c, state)
    was = @rpg.value(c, :strength)
    api.act({ modifier: { stat: "strength", value: 5 }, seconds: 60 }, actor: c)
    assert_in_delta was + 5, @rpg.value(c, :strength), 0.01
    api.act({ clear_modifier: "script" }, actor: c)
    assert_in_delta was, @rpg.value(c, :strength), 0.01
    api.move_to(c, "vale:hall")
    assert_equal "vale:hall", c.room.id
    assert_raises(YamiMUD::ValidationError) { api.move_to(c, "vale:nowhere") }
    f = c.standing("x_guild")
    api.act({ reputation: { x_guild: 10 } }, actor: c) rescue nil
    assert_operator c.standing("x_guild"), :>=, f
    assert_raises(YamiMUD::ValidationError) { api.act({ set: { gear: 1 } }, actor: c) }
    assert_raises(YamiMUD::ValidationError) { api.act({ set: { "Bad Name" => 1 } }, actor: c) }
  end

  def test_actions_of_the_world
    logic_boot
    api = @engine.api
    c = walker("Aria", "vale:yard")
    api.give_item(c, "vale:token", count: 3)
    assert_equal 3, carried(c, "vale:token")
    api.take_item(c, "vale:token", count: 2)
    assert_equal 1, carried(c, "vale:token")
    assert_raises(YamiMUD::ValidationError) { api.take_item(c, "vale:token", count: 2) }
    assert_equal 1, carried(c, "vale:token")
    api.door("vale:yard/east", :open)
    refute rm("vale:yard").get_exit("east").closed?
    api.door("vale:yard/east", :close)
    assert rm("vale:shed").get_exit("west").closed?
    assert_raises(YamiMUD::ValidationError) { api.door("vale:yard/north", :open) }
    3.times { api.act({ spawn: "vale:guard" }, actor: c) }
    g = api.things_in(c.room, proto: "vale:guard")
    assert_equal 1, g.size, "no more than its limit (1)"
    assert_same g.first, api.entity(g.first.id)
    api.act({ destroy: "subject" }, subject: g.first)
    assert_nil api.entity(g.first.id)
    assert_raises(YamiMUD::ValidationError) { api.act({ destroy: "actor" }, actor: c) }
    assert c.world
    api.act([{ condition: "smoke", seconds: 20 }], room: rm("vale:yard"))
    assert @engine.environment.condition?(rm("vale:yard"), "smoke")
    api.clear_condition("room:vale:yard", "smoke")
    refute @engine.environment.condition?(rm("vale:yard"), "smoke")
    o = walker("Bo", "vale:hall")
    api.act({ announce: "The sun is up.", scope: "area:vale" })
    assert_match(/The sun is up/, o.heard.join("\n"))
  end

  def test_actions_with_branches_scripts_and_a_dry_run
    logic_boot(<<~P)
      action_script :greet, when: { not: { flag: "rude" } }, do: [{ tell: "Hello, %{actor}." }, { set: { met: "+1" } }]
      action_script :pick, do: [{ choose: [[{ set: { picked: 1 } }], [{ set: { picked: 1 } }]] }, { if: { flag: "member" }, then: [{ tell: "in" }], else: [{ tell: "out" }] }]
    P
    c = walker("Aria", "vale:yard")
    @engine.api.run_script("greet", actor: c)
    assert_match(/Hello, /, c.heard.join("\n"))
    assert_equal 1, c["met"]
    c.set_flag("rude")
    assert_raises(YamiMUD::ValidationError) { @engine.api.run_script("greet", actor: c) }
    @engine.api.run_script("pick", actor: c)
    assert_equal 1, c["picked"]
    assert_match(/^out$/, c.session.text)
    c.clear_flag("rude")
    c.session.role = "admin"
    c.session.lines.clear
    text = type(c, "script test greet")
    assert_match(/tell: Hello, Aria\./, text)
    assert_equal 1, c["met"], "a dry run changes nothing"
  end

  # -- records, drafts, the editors -------------------------------------------------------------------

  def test_builders_write_them_as_records
    logic_boot
    c = walker("Aria", "vale:yard")
    records("trigger", { "bell" => { "on" => "enter", "attach" => ["room:vale:hall"], "do" => [{ "tell" => "Ding." }] } })
    assert_match(/Ding\./, type(c, "north"))
    assert_equal "area:vale", @l.trigger("vale:bell").origin
    assert_same @l.trigger("vale:bell"), @l.trigger("bell", near: "vale")
    area("vale").records["trigger"].delete("bell")
    @engine.world_definitions_changed
    type(c, "south")
    refute_match(/Ding\./, type(c, "north"))
    records("trigger", { "far" => { "on" => "enter", "attach" => ["world"], "do" => [{ "tell" => "x" }] },
                         "door" => { "on" => "enter", "attach" => ["area:vale"], "do" => [{ "door" => "town:gate/north", "do" => "open" }] },
                         "xp" => { "on" => "enter", "attach" => ["area:vale"], "do" => [{ "skill_xp" => { "swimming" => 5 } }] },
                         "gone" => { "on" => "enter", "attach" => ["room:vale:attic"], "do" => [{ "script" => "nope" }] } })
    assert_nil @l.trigger("vale:far"), "an area's trigger stays in its area"
    assert_nil @l.trigger("vale:door")
    assert_nil @l.trigger("vale:xp"), "only administrators"
    report = YamiMUD::Building::Validator.new(@engine).validate(area("vale"))
    assert_equal 3, report.errors.grep(/trigger (far|door|xp)/).size, report.errors.inspect
    assert(report.warnings.any? { |w| w.include?("vale:attic") })
    assert(report.warnings.any? { |w| w.include?("nope") })
  end

  # In the game, one field after the other, as docs/LOGIC.md and 'help
  # triggers' say: what is missing is said each time, and it runs once it is whole.
  def test_written_field_by_field_in_the_game
    logic_boot
    c = walker("Aria", "vale:yard")
    c.session.role = "admin"
    c.session.define_singleton_method(:draft_geo) { nil }
    type(c, "recedit trigger bell create")
    assert_match(/Not finished: a trigger needs something to do/, type(c, "recedit trigger bell set on enter"))
    assert_match(/not finished/, type(c, "trigger list"))
    assert_match(/no event for triggers/, type(c, "recedit trigger bell set on sneeze"))
    type(c, "recedit trigger bell set attach room:vale:hall")
    refute_match(/Not finished|will not run/, type(c, 'recedit trigger bell set do [{"tell": "Ding."}]'))
    assert_match(/Ding\./, type(c, "north"))
    assert_match(/This will not run: attach: an area's trigger is at something of that area/, type(c, "recedit trigger bell in vale set attach room:sanctum:hall"))
    assert_nil @l.trigger("vale:bell")
    type(c, "south")
    type(c, "recedit timer drip create")
    assert_match(/Not finished: a timer needs something to do/, type(c, "recedit timer drip set every 30s"))
    type(c, 'recedit timer drip set do [{"condition": "wet", "scope": "area:vale"}]')
    assert_equal "running", @l.timers.view("vale:drip")["state"]
    type(c, "recedit rule friend create")
    type(c, 'recedit rule friend set when {"flag": "x"}')
    assert @l.rule("vale:friend")
    warned = YamiMUD::Logic::Checker.new(@engine).area(area("vale"))
    assert(warned.any? { |sev, m| sev == "error" && m.include?("bell") })
  end

  # A zone's owner is a builder too: what they write reaches as far as their
  # zone and no further, whoever it is that walks by elsewhere.
  def test_a_record_reaches_no_further_than_its_maker
    logic_boot(<<~P)
      trigger :watch, on: :enter, attach: "world", do: [{ set: { watched: "+1" } }]
      timer :bell, every: "1h", do: [{ condition: "rung", scope: "area:vale" }]
    P
    make("mill:loft", [9, 9, 0])
    geo = @world.geography
    geo.create("north", level: geo.levels[2], name: "The North")
    area("vale").parent = "north"
    zone = geo["north"]
    try = lambda do |type, rec|
      zone.records[type] = { "x" => rec }
      @world.geo_changed!
      @engine.world_definitions_changed
      bad = @l.defs.findings.find { |s, o, _| s == "error" && o == "zone:north" }&.last
      assert_equal bad.nil?, !@l.defs.get(type, "north:x").nil?
      said = YamiMUD::Logic::Checker.new(@engine).geography(geo).select { |s, _| s == "error" }.map(&:last)
      assert_equal bad.nil?, said.empty?, "told before it is published"
      bad
    end
    give = [{ "money" => { "crowns" => 5 } }]
    %w[world player:* area:mill room:mill:loft npc:*].each { |p| assert_match(/something of that zone \(north\)/, try.("trigger", { "on" => "enter", "attach" => [p], "do" => give }), p) }
    %w[zone:north area:vale room:vale:yard npc:vale:guard].each { |p| assert_nil try.("trigger", { "on" => "enter", "attach" => [p], "do" => give }), p }
    [{ "door" => "mill:loft/up", "do" => "open" }, { "announce" => "Hear!", "scope" => "world" }, { "condition" => "x", "scope" => "area:mill" }, { "progress" => "visit:mill:loft" }, { "move" => "mill:loft" }].each do |a|
      assert_match(/its own zone only/, try.("action_script", { "do" => [a] }), a.inspect)
    end
    assert_match(/administrator/, try.("action_script", { "do" => [{ "weather" => "rain", "scope" => "zone:north" }] }))
    assert_nil try.("action_script", { "do" => [{ "condition" => "x", "scope" => "zone:north" }, { "door" => "vale:yard/east", "do" => "open" }] })
    # (the zone is made smaller: what was allowed is not any more)
    assert_nil try.("trigger", { "on" => "enter", "attach" => ["room:vale:yard"], "do" => give })
    area("vale").parent = nil
    @engine.world_definitions_changed
    assert_nil @l.defs.get("trigger", "north:x")
  end

  def test_what_belongs_to_others_stays_theirs
    logic_boot(<<~P)
      trigger :watch, on: :enter, attach: "world", do: [{ set: { watched: "+1" } }]
      timer :bell, every: "1h", do: [{ condition: "rung", scope: "area:vale" }]
    P
    make("mill:loft", [9, 9, 0])
    proto("mill:hat", "item", "name" => "a hat", "keywords" => %w[hat])
    records("trigger", { "off" => { "on" => "say", "attach" => ["room:vale:yard"], "when" => { "event" => { "text" => "off" } }, "do" => [{ "trigger" => "watch", "do" => "disable" }], "failure" => "No." },
                         "quiet" => { "on" => "say", "attach" => ["room:vale:yard"], "when" => { "event" => { "text" => "quiet" } }, "do" => [{ "timer" => "bell", "do" => "stop" }] },
                         "eat" => { "on" => "drop", "attach" => ["room:vale:yard"], "do" => [{ "destroy" => "item" }] },
                         "greedy" => { "on" => "get", "attach" => ["room:vale:yard"], "do" => [{ "destroy" => "item" }] } })
    c = walker("Aria", "vale:yard")
    assert_match(/No\./, type(c, "say off"))
    assert_equal "undone", result_of("vale:off")
    type(c, "say quiet")
    assert_equal "undone", result_of("vale:quiet")
    refute @l.off?("watch")
    assert_equal "running", @l.timers.view("bell")["state"]
    # what lies about and things of the area's own may go; what a player holds may not
    hat = @world.spawn("mill:hat", into: rm("vale:yard"))
    token = @world.spawn("vale:token", into: rm("vale:yard"))
    type(c, "get hat")
    type(c, "get token")
    assert hat.world, "a hat from elsewhere, in her hands"
    assert_nil token.world, "the area's own token"
  end

  # Values of a builder's own, never those the engine keeps in the same place.
  def test_what_belongs_to_the_engine_cannot_be_set
    logic_boot
    c = walker("Aria", "vale:yard")
    c["needs_list"] = { "food" => 1 }
    c["old_list"] = [1, 2]
    { "gear" => 1, "newcomer_purse" => "due", "triggers" => "x", "needs_list" => 0, "old_list" => 0 }.each do |k, v|
      e = assert_raises(ValidationError, k) { @engine.api.act([{ "set" => { k => v } }], actor: c) }
      assert_match(/belongs to the engine/, e.message)
    end
    @engine.api.act([{ "set" => { "visits" => "+2" } }], actor: c)
    assert_equal 2, c["visits"]
    assert_equal({ "food" => 1 }, c["needs_list"])
  end

  def test_definitions_are_checked_when_they_are_written
    logic_boot
    bad = {
      "trigger" => [{ "do" => [] }, { "on" => "sneeze", "do" => [{ "tell" => "x" }] }, { "on" => "enter" }, { "on" => "enter", "refuse" => true, "when" => { "flag" => "x" } },
                    { "on" => "before_move", "refuse" => true }, { "on" => "enter", "do" => [{ "system" => "ls" }] }, { "on" => "enter", "do" => [{ "tell" => "x", "sudo" => true }] },
                    { "on" => "enter", "do" => "tell them" }, { "on" => "enter", "attach" => ["planet:x"], "do" => [{ "tell" => "x" }] }, { "on" => "enter", "chance" => 200, "do" => [{ "tell" => "x" }] },
                    { "on" => "enter", "do" => [{ "if" => { "flag" => "x" } }] }, { "on" => "enter", "do" => [{ "door" => "x:y/north", "do" => "burn" }] }, { "on" => "custom", "do" => [{ "tell" => "x" }] }],
      "timer" => [{ "do" => [{ "tell" => "x" }] }, { "every" => "0.1s", "script" => "x" }, { "every" => "soon", "script" => "x" }, { "every" => "1h" }, { "at" => "tomorrow", "script" => "x" },
                  { "every" => "1h", "script" => "x", "downtime" => "maybe" }],
      "rule" => [{}, { "when" => { "compare" => [1] } }], "action_script" => [{}, { "do" => [{ "eval" => "1" }] }]
    }
    bad.each { |type, list| list.each { |r| assert_raises(YamiMUD::ValidationError, "#{type} #{r.inspect}") { YamiMUD::Logic::Schema.check!(type, YamiMUD::Records.check(type, r)) } } }
  end

  def test_nothing_costs_anything_without_definitions
    logic_boot
    assert_empty @l.defs.all("trigger")
    refute @engine.events.subscribed?(:before_transfer)
    refute @engine.events.subscribed?(:examined)
    assert_equal 0, @l.timers.size
  end

  def test_switched_off_in_the_settings
    logic_boot(<<~P, "logic" => { "enabled" => false })
      trigger :bell, on: :enter, attach: "area:vale", do: [{ tell: "Ding." }]
      timer :tick, every: "5s", do: [{ condition: "x", scope: "area:vale" }]
    P
    c = walker("Aria", "vale:yard")
    refute_match(/Ding/, type(c, "north"))
    assert_equal 0, @l.timers.size
  end
end
