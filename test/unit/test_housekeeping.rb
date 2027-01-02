# frozen_string_literal: true

require "test_helper"
require_relative "../environs_support"

# (1.1.8) Once a minute the engine drops what its systems still remember
# about people, things and connections that are gone (Engine#tidy_up!).
class TestHousekeeping < Minitest::Test
  include EnvironsSupport

  # (a connection that can be closed, as a real one)
  def sess(closed: false) = Struct.new(:closed) { def closed? = closed }.new(closed)

  def store(system, name) = system.instance_variable_get(name) || system.instance_variable_set(name, {}.compare_by_identity)

  def test_what_is_gone_is_dropped_and_what_is_here_stays
    environs_boot("aquatic")
    here = walker("Aria", "saltmere:bay")
    gone = walker("Bram", "saltmere:bay")
    @engine.remove_character(gone, "leaves.")
    20.times { @engine.completions.drain; pump(0.1); sleep 0.005 if gone.world }
    assert_nil gone.world
    on = sess
    off = sess(closed: true)
    by_person = [[@rpg, :@practice_mem], [@env, :@outfits], [@engine.mapping, :@own_vehicles], [@engine.combat, :@vital_cache]]
    by_session = [[@rpg, :@sent], [@rpg, :@sent_skills], [@rpg, :@sent_vitals], [@env, :@sent], [@engine.combat, :@sent],
                  [@engine.gear, :@sent_gear], [@vs, :@sent], [@engine.economy, :@sent_wallet]]
    by_person.each { |sys, iv| [here, gone].each { |c| store(sys, iv)[c] = {} } }
    by_session.each { |sys, iv| [on, off].each { |s| store(sys, iv)[s] = {} } }
    assert_operator @engine.tidy_up!, :>=, by_person.size + by_session.size
    by_person.each do |sys, iv|
      assert store(sys, iv).key?(here), "#{sys.class} #{iv} keeps who is here"
      refute store(sys, iv).key?(gone), "#{sys.class} #{iv} forgets who has left"
    end
    by_session.each do |sys, iv|
      assert store(sys, iv).key?(on), "#{sys.class} #{iv} keeps an open connection"
      refute store(sys, iv).key?(off), "#{sys.class} #{iv} forgets a closed one"
    end
  end

  def test_it_runs_by_itself_once_a_minute
    environs_boot("aquatic")
    off = sess(closed: true)
    store(@env, :@sent)[off] = {}
    pump(70, step: 5)
    refute @env.instance_variable_get(:@sent).key?(off)
  end

  def test_one_system_that_fails_does_not_keep_the_others_from_it
    environs_boot("aquatic")
    @engine.combat.define_singleton_method(:tidy) { |_| raise "broken" }
    off = sess(closed: true)
    store(@env, :@sent)[off] = {}
    @engine.tidy_up!
    refute @env.instance_variable_get(:@sent).key?(off)
  end

  def test_finished_tasks_leave_nothing_of_their_owner
    s = @engine&.scheduler || YamiMUD::Scheduler.new(clock: -> { @now ||= 0.0 })
    owner = Object.new
    busy = Object.new
    s.after(0, owner: owner) { nil }
    s.every(5, owner: busy) { nil }
    s.run_due
    eng = Struct.new(:world).new(nil)
    s.tidy(YamiMUD::Engine::Housekeeping::Sweep.new(eng))
    by = s.instance_variable_get(:@by_owner)
    refute by.key?(owner)
    assert_equal 1, by[busy].size
  end

  # Asking about a room or a person that has nothing there is not a reason to
  # remember it: rooms of ships come and go.
  def test_asking_adds_nothing_to_an_index
    environs_boot("aquatic", more: %w[showcase])
    r = @world.create_room(@world.create_area("passing", "Passing"), "one", "A room that will not stay")
    c = walker("Aria", "saltmere:bay")
    sizes = lambda do
      [[@engine.extraction, %i[@by_room @by_area]], [@engine.construction, %i[@site_idx @site_projects @owner_idx]],
       [@engine.warfare, %i[@member_idx]], [@engine.content, %i[@defs]]].map { |sys, ivs| ivs.map { |iv| sys.instance_variable_get(iv).size } }
    end
    before = sizes.call
    assert_empty @engine.extraction.deposits_in(r)
    assert_empty @engine.construction.structures_on(r)
    assert_empty @engine.construction.projects_at(r.id)
    assert_empty @engine.construction.owned_by("c:nobody")
    assert_empty @engine.warfare.factions_of(c)
    assert_empty @engine.content.all(:no_such_kind)
    assert_nil @engine.content.get(:no_such_kind, "x")
    assert_equal before, sizes.call
  end
end
