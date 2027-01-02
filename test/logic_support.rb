# frozen_string_literal: true

require_relative "mapping_support"

# Shared helpers for the tests of rules, triggers, scripts and timers
# (1.1.9): the engine with every bundled pack, a few rooms, and a pack of the
# test's own written as it would be by somebody who makes a game.
module LogicSupport
  include MappingSupport

  PLACES = { "yard" => [0, 0, 0], "hall" => [0, 1, 0], "lane" => [0, -1, 0], "shed" => [1, 0, 0] }.freeze

  # lane - yard - hall (south to north), and a shed east of the yard, with a door.
  def logic_boot(source = nil, config = {})
    pack("own", source) if source
    boot(source ? %w[own] : [], config)
    @l = @engine.logic
    places! unless @world.room("vale:yard")
    @engine
  end

  def places!
    PLACES.each { |k, at| make("vale:#{k}", at) }
    join("vale:yard", "north", "vale:hall")
    join("vale:lane", "north", "vale:yard")
    join("vale:yard", "east", "vale:shed")
    [["yard", "east"], ["shed", "west"]].each do |k, d|
      ex = rm("vale:#{k}").get_exit(d)
      ex.set_flag("door")
      ex.set_flag("closed")
    end
    proto("vale:token", "item", "name" => "a brass token", "keywords" => %w[token])
    proto("vale:key", "item", "name" => "an iron key", "keywords" => %w[key])
    proto("vale:guard", "npc", "name" => "a gate guard", "keywords" => %w[guard])
    @engine.world_definitions_changed
  end

  def proto(id, kind, data)
    a, k = id.split(":")
    @world.create_prototype(area(a), k, kind, data)
  end

  def records(type, recs, in_area: "vale")
    (area(in_area).records[type] ||= {}).merge!(recs)
    @engine.world_definitions_changed
  end

  def result_of(key) = @l.tracer.recent(name: key, limit: 1).first&.result
  def runs_of(key) = @l.tracer.count(key)&.runs.to_i
  def carried(c, proto) = YamiMUD::Logic::Checks.carried(@engine, c, proto)

  def restart_logic(hot: false)
    full_restart(hot: hot)
    @m = @engine.mapping
    @l = @engine.logic
  end

  def holds?(c, cond, **o) = @engine.api.rule?(cond, c, **o)
end
