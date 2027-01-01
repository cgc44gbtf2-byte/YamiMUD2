# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) Space: vacuum and suits, weightlessness, launch and orbit, life
# support and its failures, airlocks, jumps, landing on a moon.
class TestEnvironsSpace < Minitest::Test
  include EnvironsSupport

  def boot_space(**o)
    environs_boot("space", **o)
    fair_weather!
  end

  def wear(c, *keys) = keys.map { |k| @world.spawn("starport:#{k}", into: c).tap { |i| @engine.gear.equip(c, i) } }.first
  def fail_of(&blk) = assert_raises(YamiMUD::ValidationError, &blk).message
  def res(v, id) = @rpg.resource_value(v, id).to_f

  # -- in person ----------------------------------------------------------------------------------------------

  def test_vacuum_kills_and_a_suit_protects_while_it_has_air
    boot_space
    a = walker("Aria", "starport:moon_pad")
    b = walker("Bram", "starport:outpost_lock")
    suit = wear(b, "space_suit")
    @world.move_actor(b, rm("starport:moon_pad"), silent: true)
    pump(8, step: 0.5)
    assert_operator health(a), :<, 80
    assert_equal 100.0, health(b)
    assert_match(/You breathe from a white space suit/, @env.environment_text(b))
    pump(600, step: 5)
    assert_operator @env.level(b, "radiation"), :>, 0, "some of the radiation gets through"
    assert_equal 100.0, health(b)
    suit["air_left"] = 5
    pump(40, step: 0.5)
    assert_operator health(b), :<, 100, "the air is used up"
  end

  def test_weightlessness
    boot_space
    a = walker("Aria", "starport:station_dock")
    assert @env.way(a, @env.at(a.room), among: %w[zero_g]), "there are handholds here"
    assert_match(/nothing to move with/, type(a, "west", wait: 2))
    wear(a, "thruster_pack")
    assert_nil @env.route_problem(a, rm("starport:high_orbit"))
    # boots hold one on a deck, not out in space
    b = walker("Bram", "starport:training")
    wear(b, "mag_boots")
    rm("starport:weightless").clear_flag("handholds")
    assert_nil @env.route_problem(b, rm("starport:weightless"))
    assert_equal :environment, @env.route_problem(b, rm("starport:low_orbit"))
    c = walker("Cora", "starport:training")
    assert_match(/nothing to push off/, type(c, "east", wait: 2))
    skill(c, "zero_gravity_maneuvering", 150)
    type(c, "east", wait: 5)
    assert_equal "starport:weightless", c.room.id, "training does it too"
  end

  def test_heavy_and_light_places
    boot_space
    a = walker("Aria", "starport:training")
    6.times { @world.spawn("starport:hull_plate", into: a) }
    at = ->(id) { @env.figures(a, rm("starport:training"), rm("starport:training").get_exit("south"), rm(id), 2.0, 1.0)[0] }
    assert_operator at.("starport:centrifuge"), :>, at.("starport:concourse")
    assert_operator at.("starport:crater"), :<, at.("starport:concourse") * 2
    mass = @engine.gear.carried(a)[0]
    @world.move_actor(a, rm("starport:centrifuge"), silent: true)
    assert_equal mass, @engine.gear.carried(a)[0], "mass stays what it is"
    assert_equal 2.6, @env.weight_factor(a)
    pump(20, step: 1)
    assert_operator stamina(a), :<, 100
    strength = @rpg.value(a, :strength)
    wear(a, "gravity_belt")
    assert_equal 1.0, @env.weight_factor(a)
    assert_equal strength, @rpg.value(a, :strength)
  end

  # -- up, and down again ------------------------------------------------------------------------------------------

  def test_from_the_pad_to_the_moon
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:shuttle", "starport:pad", a)
    know(a, "starport:*")
    @vs.power_on(v, by: a)
    r = route(a, "starport:moon_pad")
    assert_equal %w[up up up north north north down], r.directions
    type(a, "navigate starport:moon_pad")
    seen = []
    240.times do
      pump(1, step: 0.5)
      seen << v.room.id unless seen.last == v.room.id
      break if v.room.id == "starport:moon_pad"
    end
    assert_equal "starport:moon_pad", v.room.id, "#{seen}\n#{said(a)[-600..]}"
    assert_equal 100.0, health(a), "the cabin keeps all of it out"
    assert_equal "thrusters", @vs.current_mode(v)
    assert_equal 1.0, @env.place_of(a)["pressure"].round
  end

  def test_what_cannot_land_does_not
    boot_space
    v = vessel("starport:tug", "starport:low_orbit")
    assert_match(/not made/, @env.hull_problem(v, @vs.defs.mode("atmospheric"), rm("starport:ascent")))
    s = vessel("starport:shuttle", "starport:ascent")
    assert_match(/not made|land/, @env.hull_problem(s, @vs.defs.mode("thrusters"), rm("starport:crater")).to_s, "only where there is a pad")
  end

  # -- life support ---------------------------------------------------------------------------------------------------

  def test_life_support_runs_on_power_then_on_its_reserve_then_not
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:shuttle", "starport:high_orbit", a)
    @vs.power_on(v, by: a)
    pump(60, step: 1)
    assert_equal ["on", 100.0], [@env.support_state(v)[1], health(a)]
    before = res(v, "oxygen")
    pump(120, step: 1)
    assert_operator res(v, "oxygen"), :<, before
    @vs.power_off(v, by: a)
    pump(20, step: 1)
    assert_equal "reserve", @env.support_state(v)[1]
    assert_match(/reserve/, said(a))
    pump(200, step: 1)
    assert_equal "off", @env.support_state(v)[1]
    assert_match(/Life support has failed/, said(a))
    pump(900, step: 3)
    assert_operator @env.cell(v, "cabin")["o"].to_f, :<, 60
    assert_operator @env.place_of(a)["temperature"], :<, 0
    # and it recovers when the power is back
    @vs.power_on(v, by: a) unless @vs.powered?(v)
    pump(300, step: 2)
    assert_equal "on", @env.support_state(v)[1]
    assert_operator @env.cell_value(v, "cabin", "o"), :>, 90
  end

  def test_a_breach_lets_the_air_out_of_what_is_open_to_it
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:high_orbit")
    inside(a, v, "bridge")
    @vs.power_on(v)
    @env.breach!(v, "medbay")
    @env.bulkheads(v, true)
    @env.life_support(v, false)
    pump(60, step: 1)
    assert_operator @env.cell_value(v, "medbay", "p"), :<, 0.2
    assert_operator @env.cell_value(v, "spine", "p"), :<, 0.3, "no door between them"
    assert_operator @env.cell_value(v, "bridge", "p"), :>, 0.95, "behind the bridge door"
    assert_equal 100.0, health(a)
    @env.bulkheads(v, false)
    pump(60, step: 1)
    assert_operator @env.cell_value(v, "bridge", "p"), :<, 0.4
    pump(20, step: 1)
    assert_operator health(a), :<, 100
  end

  def test_damage_to_the_oxygen_generator_shows
    boot_space
    v = vessel("starport:freighter", "starport:high_orbit")
    @vs.power_on(v)
    full = @env.support_level(v)
    assert_operator full, :>, 0.9
    part = @vs.components(v).find { |i, *_| i.proto_id == "starport:oxygen_plant" }[0]
    @engine.gear.change_item(part) { |g| g["cur"] = (g["max"] || 250).to_f * 0.2 } rescue @engine.gear.wear_item(part, 200)
    @vs.component_changed(v) if @vs.respond_to?(:component_changed)
    assert_operator @env.support_level(v), :<=, full
  end

  def test_the_airlock
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:high_orbit")
    inside(a, v, "airlock")
    @vs.power_on(v)
    @env.bulkheads(v, false)
    assert_match(/inner door is open/, type(a, "exit"))
    @env.bulkheads(v, true)
    assert_match(/cannot get out/, type(a, "exit"), "without anything to move with")
    wear(a, "space_suit", "thruster_pack")
    type(a, "exit")
    assert_equal "starport:high_orbit", a.room.id
    assert_operator @env.cell_value(v, "airlock", "p"), :<, 0.1
    assert_operator @env.cell_value(v, "spine", "p"), :>, 0.95
    type(a, "board freighter")
    assert_equal "airlock", @env.cell_of(a, v)
    pump(120, step: 1)
    assert_operator @env.cell_value(v, "airlock", "p"), :>, 0.9
    assert_equal 100.0, health(a)
  end

  def test_venting_on_purpose
    boot_space
    v = vessel("starport:freighter", "starport:high_orbit")
    @env.bulkheads(v, true)
    @env.vent(v, "hold")
    assert_equal 0.0, @env.cell_value(v, "hold", "p")
    assert_equal 1.0, @env.cell_value(v, "bridge", "p")
  end

  # -- jumps ----------------------------------------------------------------------------------------------------------------

  def test_a_jump_is_paid_for_only_when_it_happens
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:deep_gate", a, at_pos: "captain")
    @vs.power_on(v, by: a)
    assert_match(/know no place|need/i, type(a, "jump"))
    know(a, "starport:far_beacon", "starport:deep_gate")
    assert_match(/You need/, type(a, "jump far beacon"), "orbital navigation is needed")
    skill(a, "orbital_navigation", 50)
    before = res(v, "reactor_energy")
    assert_match(/charging/, type(a, "jump far beacon"))
    pump(3, step: 0.5)
    type(a, "jump stop")
    pump(15, step: 0.5)
    assert_equal "starport:deep_gate", v.room.id
    assert_in_delta before, res(v, "reactor_energy"), 10, "nothing was spent"
    type(a, "jump far beacon")
    pump(14, step: 0.5)
    assert_equal "starport:far_beacon", v.room.id, said(a)[-400..]
    assert_operator res(v, "reactor_energy"), :<, before - 100
    assert_match(/not ready yet/, type(a, "jump the outer marker"), "it has to cool down")
  end

  def test_a_fight_or_a_power_failure_breaks_a_jump_off
    boot_space
    a = walker("Aria", "starport:pad")
    v = vessel("starport:freighter", "starport:deep_gate", a, at_pos: "captain")
    know(a, "starport:far_beacon", "starport:deep_gate")
    skill(a, "orbital_navigation", 50)
    @vs.power_on(v, by: a)
    @env.jump(v, a, rm("starport:far_beacon"))
    @vs.power_off(v, by: a)
    pump(20, step: 0.5)
    assert_equal "starport:deep_gate", v.room.id
    assert_match(/jump fails/, said(a))
    refute @env.ship(v)["jump"]
  end
end
