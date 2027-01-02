# frozen_string_literal: true

require_relative "../test_helper"

class TestCommandRegistry < Minitest::Test
  def setup
    @r = YamiMUD::Commands::Registry.new
    noop = proc { |_c| nil }
    @r.register("north", aliases: ["n"], priority: 200, &noop)
    @r.register("news", &noop)
    @r.register("get", priority: 50, &noop)
    @r.register("give", &noop)
    @r.register("goto", capability: "build", &noop)
    @r.register("quit", abbrev: false, &noop)
  end

  def test_exact_alias_and_prefix_resolution
    assert_equal "north", @r.lookup("n", "player").name
    assert_equal "north", @r.lookup("no", "player").name
    assert_equal "news", @r.lookup("new", "player").name
    assert_equal "get", @r.lookup("g", "player").name
    assert_equal "give", @r.lookup("gi", "player").name
    assert_nil @r.lookup("qui", "player"), "quit cannot be abbreviated"
    assert_equal "quit", @r.lookup("quit", "player").name
  end

  def test_permissions_hide_commands
    assert_nil @r.lookup("goto", "player")
    assert_equal "goto", @r.lookup("goto", "builder").name
    refute_includes @r.available_to("player").map(&:name), "goto"
  end

  def test_owner_override_and_unregister
    assert_raises(YamiMUD::ContentError) { @r.register("get", owner: "pack:x") { nil } }
    @r.register("get", owner: "pack:x", override: true) { nil }
    assert_equal "pack:x", @r.find("get").owner
    @r.unregister_owner("pack:x")
    assert_equal :core, @r.find("get").owner
  end

  def test_invalid_names
    assert_raises(YamiMUD::ContentError) { @r.register("bad name") { nil } }
    assert_raises(YamiMUD::ContentError) { @r.register("ok") }
  end

  def test_zero_arity_handlers_run_with_context_as_self
    cmd = @r.register("hi") { reply("hello #{args}") }
    ctx = Struct.new(:args, :out) { def reply(m) = (self.out = m) }.new("there")
    cmd.call(ctx)
    assert_equal "hello there", ctx.out
  end

  # (1.1.8) A line of five hundred words is not five hundred searches through
  # everything that is carried.
  def test_names_are_tried_with_a_reasonable_number_of_words
    assert_equal [3, 2, 1], YamiMUD::Targeting.runs(3).to_a
    assert_equal YamiMUD::Targeting::NAME_WORDS.downto(1).to_a, YamiMUD::Targeting.runs(500).to_a
    assert_empty YamiMUD::Targeting.runs(0).to_a
    assert_empty YamiMUD::Targeting.runs(-1).to_a
  end
end
