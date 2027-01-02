# frozen_string_literal: true

require "test_helper"
require_relative "../environs_support"
require_relative "../leak_support"

# (1.1.8) What a round of play on the water, in space and on the maps creates
# and removes again must become garbage, and nothing in the engine may grow
# with the number of rounds: see test_leaks.rb. A ship brings rooms of its
# own, in an area of its own, which are gone with it.
#
# The engine goes through its notes once a minute (Engine#tidy_up!): settle
# lets hours pass, so what is still there afterwards would stay for good.
# It is always the same people who play: what the game keeps about everybody
# who ever played (records, ranks, notes) is meant to stay.
class TestEnvironsLeaks < Minitest::Test
  include EnvironsSupport
  include LeakSupport

  CACHE = /\Aengine\.@appearance\.@cache/ # (as large as the policy says, whoever is described)

  def settle
    24.times { pump(300, step: 300) }
    @engine.tidy_up!
    @engine.save_all!
    20.times do
      @engine.completions.drain
      break if @world.instance_variable_get(:@pending_writes).to_a.empty?

      sleep 0.02
    end
  end

  def logout(c)
    c.session&.define_singleton_method(:closed?) { true }
    @engine.remove_character(c, "leaves.")
    40.times do
      break unless c.world

      sleep 0.01
      @engine.completions.drain
      pump(0.1)
    end
    flunk "#{c.name} never left" if c.world
  end

  def boot_all
    environs_boot("aquatic", "aviation", "space", more: %w[showcase])
    @map = @engine.mapping
    fair_weather!
  end

  # Somebody aboard, and everything a ship does; then it is gone, in the
  # middle of what it was doing.
  def voyage(proto, at, name, seat)
    c = walker(name, at)
    v = vessel(proto, at, c, at_pos: seat)
    rooms = @vs.interior_rooms(v).to_a
    @vs.power_on(v, by: c)
    yield c, v
    pump(1, step: 0.5)
    refute_empty rooms, "#{proto} has rooms of its own"
    @world.destroy(v)
    pump(3, step: 0.5)
    logout(c)
    [c, v, *rooms]
  end

  # Everything that is worked out about a place and kept for the next time.
  def look_round(c)
    @env.at(c.room)
    type(c, "map")
    type(c, "atlas")
    type(c, "environment")
    @map.area_header(c.room.area) if @map.respond_to?(:area_header)
  end

  def test_ships
    boot_all
    turning = jumping = 0
    check_leaks("ships", ignore: [CACHE]) do |i|
      gone = voyage("saltmere:freighter", "saltmere:bay", "Aria", "captain") do |c, v|
        look_round(c)
        @env.turn(v, (YamiMUD::Environs::CombatLink::BEARINGS - [@env.heading(v)]).first, by: c)
        turning += 1
      end
      gone + voyage("starport:freighter", "starport:deep_gate", "Bram", "captain") do |c, v|
        look_round(c)
        skill(c, "orbital_navigation", 50)
        know(c, *@world.areas["starport"].rooms.keys)
        if (t = @env.jump_targets(v, c).first)
          @env.jump(v, c, t)
          jumping += 1
        end
      end
    end
    assert_operator turning, :>, 20, "they were turning when they went"
    assert_operator jumping, :>, 20, "they were charging when they went"
    assert_empty @env.instance_variable_get(:@turning).to_a
    assert_empty @env.instance_variable_get(:@jumps)
  end

  def test_swimmers_and_travelers
    boot_all
    check_leaks("swimmers", ignore: [CACHE]) do |i|
      c = walker("Cora", "saltmere:bay")
      look_round(c)
      know(c, *@world.areas["saltmere"].rooms.keys)
      type(c, "dive")
      pump(5, step: 0.5)
      type(c, "surface")
      type(c, "travel lighthouse")
      pump(5, step: 0.5)
      logout(c)
      [c]
    end
  end
end
