# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../logic_support"
require_relative "../leak_support"

# (1.1.9) Somebody fights an NPC that stays where it is, sits down, has an
# effect that lasts a day, and leaves the game: what the long workload found
# still in memory after that.
class TestFightLeaks < Minitest::Test
  include LogicSupport
  include LeakSupport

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

  def test_nobody_is_kept_by_those_they_fought
    logic_boot
    proto("vale:bench", "item", "name" => "a bench", "keywords" => %w[bench], "flags" => ["no_take"], "mechanism" => { "furniture" => { "capacity" => 1, "positions" => %w[sit] } })
    bench = @world.spawn("vale:bench", into: rm("vale:yard"))
    wolf = @world.spawn("arena:dummy", into: rm("vale:yard"))
    @rpg.ensure_stats(wolf) if @rpg.respond_to?(:ensure_stats)
    known = 0
    refs = Array.new(8) do |i|
      Thread.new do
        c = walker("Cora#{(97 + i).chr}", "vale:yard")
        assert @engine.interactions.free_for?(bench, "sit", c), "the seat of who left is free"
        @rpg.apply_modifier(c, { stat: :strength, op: "add", value: 1, source: "test", duration: 86_400 })
        @c.engage(c, wolf)
        wolf.fighter.recent_defenses << [@c.clock_now, c]
        wolf.fighter.counter_against = c
        pump(3, step: 0.2)
        known += 1 if @c.engaged?(c)
        @c.leave(c)
        @engine.interactions.use_furniture(c, bench, "sit")
        logout(c)
        WeakRef.new(c)
      end.value
    end
    assert_equal 8, known
    assert @engine.interactions.free_for?(bench, "sit", wolf)
    @c.leave(wolf) if @c.engaged?(wolf)
    8.times do
      pump(60, step: 5)
      @c.run_timeline
      @engine.tidy_up!
    end
    @engine.save_all!
    @engine.completions.drain
    5.times { GC.start(full_mark: true, immediate_sweep: true) }
    # (the collector may take one or two for still in use; before 1.1.9 it was all of them)
    assert_operator refs.count(&:weakref_alive?), :<=, 3
  end

  # A fight at a training dummy may never end: others go on while players
  # come and go.
  def test_a_fight_that_never_ends_keeps_nobody
    logic_boot
    proto("vale:bench", "item", "name" => "a bench", "keywords" => %w[bench])
    a = @world.spawn("arena:dummy", into: rm("vale:yard"))
    b = @world.spawn("arena:dummy", into: rm("vale:yard"))
    @c.engage(a, b)
    eng = @c.engagement_of(a)
    refs = Array.new(8) do |i|
      Thread.new do
        c = walker("Dora#{(97 + i).chr}", "vale:yard")
        @c.engage(c, a)
        @c.engagement_of(a).then do |e|
          e.note_damage(a, c, 5)
          e.note_damage(c, a, 3)
          e.note_support(c, b, 2)
          e.add_threat(a, c, 4)
        end
        @c.set_state(c, "stunned", duration: 86_400)
        logout(c)
        WeakRef.new(c)
      end.value
    end
    eng = @c.engagement_of(a) || eng
    assert_equal 40.0, eng.damage[a].values.sum
    2.times do
      @c.engage(a, b)
      pump(60, step: 5)
      @c.run_timeline
      @engine.tidy_up!
    end
    assert @c.engaged?(a), "the fight goes on"
    assert_equal 40.0, @c.engagement_of(a).damage[a][YamiMUD::Combat::DEPARTED]
    assert_operator a.fighter.last_known.size, :<=, 2
    @engine.save_all!
    @engine.completions.drain
    5.times { GC.start(full_mark: true, immediate_sweep: true) }
    assert_operator refs.count(&:weakref_alive?), :<=, 3
  end

  # An effect still ends for somebody who came back.
  def test_an_effect_ends_after_a_visit_elsewhere
    logic_boot
    c = walker("Cora", "vale:yard")
    was = @rpg.value(c, :strength)
    @rpg.apply_modifier(c, { stat: :strength, op: "add", value: 5, source: "test", duration: 600 })
    assert_equal was + 5, @rpg.value(c, :strength)
    3.times do
      pump(60, step: 10)
      @engine.tidy_up!
    end
    assert_operator @rpg.queued_expiries, :>, 0
    pump(480, step: 10)
    assert_equal was, @rpg.value(c, :strength)
  end
end
