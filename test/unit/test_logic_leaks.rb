# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../logic_support"
require_relative "../leak_support"

# What triggers, timers, diagnostics, kinds of messages and imports keep of
# people and things that are gone: nothing (1.1.9).
class TestLogicLeaks < Minitest::Test
  include LogicSupport
  include LeakSupport

  # (caches that are emptied as a whole, or have a limit of their own; the last runs, 500 of them)
  CACHE = /\Aengine\.(?:@world\.@(?:env|space|light|terrain|zone)\w*|@mapping|@gear\.@\w+_cache|@appearance\.@cache|@logic\.@tracer\.@rows|@diagnostics\.@samples|@environs\.@\w+_cache)/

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

  SOURCE = <<~P
    rule :near, when: { compare: ["room.players", ">=", 1] }
    trigger :hello, on: :enter, attach: "room:vale:yard", when: { rule: "near" }, cooldown: 1, do: [{ set: { seen: "+1" } }, { tell: "Hello.", kind: "environment" }]
    trigger :fuse, on: :spawn, attach: "item:vale:token", who: "anyone", do: [{ timer: "fuse", for: "subject" }]
    trigger :watched, on: :leave, do: [{ echo: "It watches you go." }]
    timer :fuse, after: "20s", owner: :entity, start: :manual, do: [{ destroy: "subject" }]
    timer :mine, every: "10s", owner: :entity, start: :manual, do: [{ set: { mine: "+1" }, who: "subject" }]
  P

  def test_people_and_things_come_and_go
    logic_boot(SOURCE)
    burnt = 0
    check_leaks("triggers and timers", ignore: [CACHE]) do |i|
      c = walker("Cora", "vale:lane")
      things = Array.new(6) { @world.spawn("vale:token", into: rm("vale:yard")) }
      assert_equal 6, @l.timers.names.count { |n| n.start_with?("fuse@") }
      @l.hang(things[0], "watched")
      type(c, "messages hide movement")
      type(c, "north")
      type(c, "south")
      @engine.api.start_timer("mine", owner: c)
      @engine.api.stop_timer("mine", owner: c)
      @engine.diagnostics.snapshot!("same")
      @engine.diagnostics.probe.trace!({ "thing" => things[1].id }, session: c.session)
      @engine.diagnostics.probe.measure!(0.1)
      things.first(3).each { |x| @world.destroy(x) }
      pump(25, step: 1)
      burnt += things.last(3).count { |x| x.world.nil? }
      assert_empty(@l.timers.names.select { |n| n.start_with?("fuse@") })
      @engine.diagnostics.probe.stop!
      doc = @engine.exchange.export(["area:vale"])
      YamiMUD::Exchange::Importer.new(@engine).plan(doc, names: { "vale" => "vale#{i}" })
      logout(c)
      [c, *things]
    end
    assert_operator burnt, :>, 20
    assert_empty @engine.diagnostics.orphans
    assert_empty @engine.diagnostics.obsolete
  end

  # A pack that is reloaded leaves nothing of its older self: no handler, no
  # timer, no definition.
  def test_reloads_leave_nothing
    logic_boot(SOURCE)
    sel = YamiMUD::Content::Selective.new(@engine)
    numbers = lambda do
      { "tasks" => @engine.scheduler.size, "timers" => @l.timers.names.sort, "handlers" => @engine.events.all.transform_values(&:size), "commands" => @engine.commands.all.size }
    end
    once = lambda do |i|
      pack("own", "#{SOURCE}\non(:actor_entered) { |_e| #{i} }\ntimer :tick, every: '#{500 + (i % 3)}s', do: [{ condition: 'x', scope: 'area:vale' }]")
      old = @engine.loader.loaded["own"]
      i.even? ? @engine.loader.reload("own") : sel.apply!(sel.plan("own", %w[triggers timers events]))
      WeakRef.new(old)
    end
    2.times { |i| Thread.new { once.call(i) }.join }
    before = numbers.call
    refs = Array.new(20) { |i| Thread.new { once.call(i) }.value }
    assert_equal before, numbers.call
    5.times { GC.start(full_mark: true, immediate_sweep: true) }
    assert_operator refs.count(&:weakref_alive?), :<=, 3, "older versions of the pack are still held"
    assert_equal 1, @l.timers.names.count("tick")
    assert_equal(1, @engine.events.subscribers(:actor_entered).count { |x| x.owner.to_s == "pack:own" })
  end
end
