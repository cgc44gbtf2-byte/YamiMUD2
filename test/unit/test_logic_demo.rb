# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../logic_support"

# The optional pack logic_demo (docs/LOGIC.md#the-demonstration): each of the
# things it shows, as a player sees them, and that it keeps to itself.
class TestLogicDemo < Minitest::Test
  include LogicSupport

  def demo(config = {})
    boot(%w[logic_demo], config)
    @l = @engine.logic
    @engine
  end

  def door = rm("demohall:hall").get_exit("north")
  def tokens(room = "demohall:machines") = rm(room).items.count { |i| i.proto_id == "demohall:token" }
  def put(c, room) = @world.place_character(c, rm(room))

  def later(seconds)
    pump(seconds, step: 1)
  end

  def test_a_token_from_the_press_opens_the_locked_door_for_a_while
    demo
    assert_empty @l.defs.problems
    c = walker("Aria", "demohall:hall")
    assert_match(/locked/i, type(c, "open north"))
    assert_match(/needs a brass token/, type(c, "turn wheel"))
    assert door.flag?("locked")

    put(c, "demohall:machines")
    assert_match(/three tokens/, type(c, "pull lever"))
    later(5)
    type(c, "pull lever")
    later(70)
    assert_equal 3, tokens, "three, however often somebody pulls"
    type(c, "get token")
    put(c, "demohall:hall")
    assert_match(/swings open/, type(c, "turn wheel"))
    refute door.flag?("locked")
    refute door.closed?
    assert_equal 0, carried(c, "demohall:token"), "the token is spent"
    assert_match(/open already/, type(c, "turn wheel")) if @world.spawn("demohall:token", into: c)
    assert_equal 1, carried(c, "demohall:token"), "and the next one is not spent for nothing"
    type(c, "north")
    assert_equal "demohall:vault", c.room.id
    c.session.lines.clear
    later(40)
    assert_match(/its lock clicks/, c.heard.join("\n"))
    assert door.flag?("locked") && door.closed?
    assert rm("demohall:vault").get_exit("south").flag?("locked"), "on both sides"
    type(c, "ladder")
    assert_equal "demohall:machines", c.room.id, "nobody is shut in"
  end

  def test_one_rule_decides_about_the_office_and_the_greeting
    demo
    c = walker("Aria", "demohall:hall")
    assert_match(/does not open for you/, type(c, "east"))
    type(c, "up")
    assert_match(/Welcome, \S+\. Would you like a task/, c.heard.join("\n"))
    badge = @world.spawn("demohall:badge", into: c)
    type(c, "down")
    type(c, "east")
    assert_equal "demohall:office", c.room.id
    @world.destroy(badge)
    type(c, "west")
    assert_match(/does not open/, type(c, "east"))
    later(60)
    c.heard.clear
    c.quest_log["completed"]["demohall:demo_round"] = 1
    type(c, "up")
    assert_match(/The office is open to you/, c.heard.join("\n"))
    c.set_flag("demo_barred")
    type(c, "down")
    assert_match(/does not open/, type(c, "east"), "all of it has to hold")
  end

  def test_the_quest_lights_the_lamps_for_everybody
    demo
    c = walker("Aria", "demohall:gallery")
    far = walker("Borin", "demohall:office")
    type(c, "quest accept round")
    %w[machines glasshouse].each do |r|
      put(c, "demohall:hall")
      type(c, r == "machines" ? "south" : "west")
    end
    put(c, "demohall:gallery")
    refute @engine.environment.condition?(rm("demohall:gallery"), "demo_lamps")
    done = type(c, "quest complete round")
    assert_equal 1, c.quest_log["completed"]["demohall:demo_round"], done
    assert @engine.environment.condition?(rm("demohall:gallery"), "demo_lamps")
    assert_match(/lamps of the gallery light up/, far.heard.join("\n"))
    later(310)
    refute @engine.environment.condition?(rm("demohall:gallery"), "demo_lamps")
  end

  def test_mist_for_a_minute
    demo
    c = walker("Aria", "demohall:glasshouse")
    assert_match(/Mist pours/, type(c, "turn valve"))
    assert @engine.environment.condition?(c.room, "demo_mist")
    c.heard.clear
    later(70)
    assert_match(/The mist clears/, c.heard.join("\n"))
    refute @engine.environment.condition?(c.room, "demo_mist")
  end

  def test_the_shutter_moves_by_itself
    demo
    c = walker("Aria", "demohall:machines")
    seen = lambda do
      c.heard.clear
      later(122)
      c.heard.join("\n")[/rolls (up|down)/, 1]
    end
    assert_equal %w[up down up], [seen.(), seen.(), seen.()]
  end

  # The press goes on where it was, and makes up for what was due.
  def test_production_goes_on_after_a_restart
    demo
    c = walker("Aria", "demohall:machines")
    type(c, "pull lever")
    later(22)
    assert_equal 1, tokens
    name = @l.timers.names.find { |n| n.start_with?("demo_press@") }
    assert_equal 1, @l.timers[name]["runs"]
    @engine.save_all!
    @engine.shutdown!
    @t += 600
    full_boot(%w[logic_demo])
    @m = @engine.mapping
    @l = @engine.logic
    pump(5, step: 0.5)
    assert_equal 3, tokens, "the two that were due"
    later(60)
    assert_equal 3, tokens
  end

  # Nothing of it is anywhere but in its own area, and it needs no other pack.
  def test_it_keeps_to_itself
    demo
    @world.areas.each_value do |a|
      a.rooms.each_value { |r| r.exits.each_value { |x| assert_equal a.key == "demohall", x.to.start_with?("demohall:"), "#{r.id} #{x.direction}" } }
    end
    used = @l.defs.all("trigger").values + @l.defs.all("timer").values
    assert(used.all? { |d| d.pack == "logic_demo" || d.area == "demohall" }, "no other pack uses them")
    YAML.load_file(File.join(YamiMUD::ROOT, "config", "yamimud.yml")).then { |c| refute_includes c["game"]["content_packs"], "logic_demo" }
    @engine.shutdown!

    cfg = { "game" => { "content_packs" => %w[example logic_demo], "start_room" => "sanctum:hall", "strict_content" => true }, "logic_demo" => { "entrance" => "sanctum:garden east" } }
    @engine = Engine.new(build_config(tmpdir.tap { |d| FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), d) }, cfg))
    @engine.boot!
    w = @engine.world
    assert_empty @engine.logic.defs.problems
    assert_equal %w[demohall:hall sanctum:garden], [w.room("sanctum:garden").exits["east"].to, w.room("demohall:hall").exits["down"].to]
  end
end
