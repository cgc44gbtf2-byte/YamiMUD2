# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../logic_support"

# Parts of a pack put into force while the game runs (1.1.9).
class TestSelectiveReload < Minitest::Test
  include LogicSupport

  SRC = <<~P.freeze
    command("hello") { |ctx| ctx.reply("Hello, old.") }
    command("gone") { |ctx| ctx.reply("Still here.") }
    on(:said) { |e| e[:actor]["heard"] = "old" }
    rule :guest, when: { flag: "member" }, why: "being a member"
    trigger :bell, on: :enter, attach: "room:vale:hall", do: [{ tell: "Old bell." }]
    trigger :leaving, on: :enter, attach: "room:vale:hall", do: [{ tell: "Leaving soon." }]
    timer :tick, every: "60s", do: [{ condition: "ticked", scope: "area:vale" }]
    help_topic :vale, "The vale, as it was."
    damage_type :chill, name: "Chill"
    material :rime, name: "Rime"
    combat_action :nudge, name: "Nudge", category: :basic_attack, kind: :attack, uses: :unarmed
    rpg_skill :whistling, name: "Whistling", category: :combat
  P

  def rewrite(src) = File.write(File.join(@root, "content", "own", "pack.rb"), src)
  def sel = YamiMUD::Content::Selective.new(@engine)

  def reload(*parts)
    pl = sel.plan("own", parts)
    sel.apply!(pl)
    pl
  end

  def what(plan) = plan.changes.map { |_, how, x| "#{how} #{x}" }.sort

  def setup_game
    logic_boot(SRC)
    @a = walker("Aria", "vale:yard")
  end

  def test_only_the_chosen_part_changes
    setup_game
    rewrite(SRC.gsub("Old bell.", "New bell.").gsub("Hello, old.", "Hello, new.").sub(/^trigger :leaving.*$/, "").sub("as it was", "as it is").gsub('= "old"', '= "new"'))
    pl = sel.plan("own", %w[triggers])
    assert pl.ok?
    assert_equal ["changed trigger bell", "removed trigger leaving"], what(pl)
    assert_match(/Old bell/, type(@a, "north"), "a plan changes nothing")
    type(@a, "south")
    sel.apply!(pl)
    text = type(@a, "north")
    assert_match(/New bell/, text)
    refute_match(/Leaving soon/, text)
    assert_match(/Hello, old/, type(@a, "hello"))
    type(@a, "say x")
    assert_equal "old", @a["heard"]
    reload("commands")
    assert_match(/Hello, new/, type(@a, "hello"))
    reload("events")
    type(@a, "say x")
    assert_equal "new", @a["heard"]
    assert_equal 1, @engine.events.subscribers(:said).count { |s| s.owner == "pack:own" }, "no handler is left over"
    assert_match(/as it was/, type(@a, "help vale"))
    reload("presentation")
    assert_match(/as it is/, type(@a, "help vale"))
    assert_empty sel.plan("own", %w[triggers commands presentation conditions timers]).changes
  end

  def test_commands_that_are_gone_and_timers_that_go_on
    setup_game
    pump(20, step: 1)
    left = @l.timers.view("tick")["remaining"]
    rewrite(SRC.sub(/^command\("gone"\).*$/, "").sub("timer :tick, every: \"60s\"", "timer :tick, every: \"60s\", downtime: \"skip\"") + "timer :tock, every: '5s', do: [{ condition: 'tocked', scope: 'area:vale' }]\n")
    assert_match(/Still here/, type(@a, "gone"))
    reload("commands", "timers")
    refute_match(/Still here/, type(@a, "gone"))
    assert_in_delta left, @l.timers.view("tick")["remaining"], 1
    assert_equal "skip", @l.timers.view("tick")["downtime"]
    assert @l.timers["tock"]
    rewrite(SRC.sub(/^timer :tick.*$/, ""))
    reload("timers")
    assert_nil @l.timers["tick"]
    assert_nil @l.timers["tock"]
  end

  def test_abilities_equipment_and_proficiencies
    setup_game
    assert_equal "Nudge", @c.defs.action("nudge").name
    rewrite(SRC.sub('name: "Nudge"', 'name: "Shove"').sub('name: "Chill"', 'name: "Frost"').sub('name: "Whistling"', 'name: "Piping"'))
    pl = reload("abilities")
    assert_equal ["changed combat_action nudge"], what(pl)
    assert_equal "Shove", @c.defs.action("nudge").name
    assert_equal "Chill", @g.defs.damage("chill").name
    reload("equipment")
    assert_equal "Frost", @g.defs.damage("chill").name
    reload("proficiencies")
    assert_equal "Piping", @rpg.defs.find("whistling").name
    rewrite(SRC.sub(/^rpg_skill.*$/, ""))
    pl = sel.plan("own", %w[proficiencies])
    refute pl.ok?, "what characters have learned is not taken away like that"
    assert_raises(YamiMUD::ContentError) { sel.apply!(pl) }
    assert @rpg.defs.find("whistling")
  end

  def test_what_is_wrong_changes_nothing
    setup_game
    rewrite(SRC.sub("trigger :bell, on: :enter", "trigger :bell, on: :sneeze"))
    assert_raises(YamiMUD::ContentError) { sel.plan("own", %w[triggers]) }
    rewrite("this is no ruby (")
    assert_raises(YamiMUD::ContentError, SyntaxError) { sel.plan("own", %w[triggers]) }
    rewrite(SRC + "command('look') { |ctx| ctx.reply('mine') }\n")
    pl = sel.plan("own", %w[commands])
    refute pl.ok?
    assert_match(/look/, pl.problems.join)
    assert_match(/Old bell/, type(@a, "north"))
    assert_raises(YamiMUD::ContentError) { sel.plan("own", %w[statistics]) }
    assert_raises(YamiMUD::ContentError) { sel.plan("nothing", %w[triggers]) }
  end

  def test_a_failure_while_exchanging_puts_the_old_back
    setup_game
    rewrite(SRC.gsub("Old bell.", "New bell.").gsub("Hello, old.", "Hello, new."))
    pl = sel.plan("own", %w[triggers commands])
    calls = 0
    real = @engine.method(:content_changed)
    @engine.define_singleton_method(:content_changed) { (calls += 1) == 1 ? raise("no luck today") : real.call }
    e = assert_raises(YamiMUD::ContentError) { sel.apply!(pl) }
    assert_match(/previous ones are back/, e.message)
    assert_match(/Old bell/, type(@a, "north"))
    assert_match(/Hello, old/, type(@a, "hello"))
    sel.apply!(sel.plan("own", %w[triggers commands]))
    type(@a, "south")
    assert_match(/New bell/, type(@a, "north"))
  end

  def test_what_is_still_used_is_said
    setup_game
    proto("vale:icicle", "item", "name" => "an icicle", "gear" => { "category" => "weapon", "material" => "rime", "weapon" => { "class" => "sword" } })
    rewrite(SRC.sub(/^material.*$/, ""))
    pl = sel.plan("own", %w[equipment])
    assert(pl.warnings.any? { |w| w.include?("item vale:icicle") }, pl.to_h.inspect)
    dep = YamiMUD::Content::Dependencies.new(@engine)
    assert_includes dep.users("material", "rime"), "item vale:icicle"
    assert_includes dep.uses("item", "vale:icicle"), %w[material rime]
  end

  def test_the_command_and_prototypes_from_the_packs_files
    setup_game
    @a.session.role = "owner"
    FileUtils.mkdir_p(File.join(@root, "content", "own", "world"))
    doc = { "format" => 2, "key" => "vale", "name" => "Vale", "prototypes" => [{ "id" => "vale:guard", "kind" => "npc", "data" => { "name" => "a new guard", "keywords" => ["guard"] } }] }
    File.write(File.join(@root, "content", "own", "world", "vale.json"), JSON.generate(doc))
    g = @world.spawn("vale:guard", into: rm("vale:yard"))
    rewrite(SRC.gsub("Old bell.", "New bell."))
    assert_match(/would do:.*changed\s+trigger bell/m, type(@a, "reload own check triggers"))
    assert_match(/Old bell/, type(@a, "north"))
    assert_match(/Reloaded triggers/, type(@a, "reload own triggers"))
    text = type(@a, "reload own npcs")
    n = text[/content import (\d+)/, 1] or flunk(text)
    assert_equal "a gate guard", @world.prototype("vale:guard").name
    type(@a, "content import #{n}")
    assert_equal "a new guard", @world.prototype("vale:guard").name
    assert g.world, "those that are there stay"
    assert_match(/Nothing of own/, type(@a, "reload own triggers"))
    assert_match(/cannot be reloaded by itself/, type(@a, "reload own currencies"))
    assert_match(/triggers/, type(@a, "reload parts"))
    @a.session.role = "admin"
    refute_match(/Reloaded|changed/, type(@a, "reload own triggers"))
  end
end
