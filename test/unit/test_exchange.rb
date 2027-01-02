# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../logic_support"

# World content as files: out of one game, into another (1.1.9, docs/EXCHANGE.md).
class TestExchange < Minitest::Test
  include LogicSupport

  X = YamiMUD::Exchange

  def staff(name = "Aria", at = "vale:yard")
    c = walker(name, at)
    c.session.role = "admin"
    c
  end

  # An area with something of everything, and one that it leads to.
  def furnish!
    logic_boot
    area("vale").builders.concat(%w[secretbuilder])
    make("mill:loft", [9, 9, 0])
    join("vale:hall", "up", "mill:loft")
    records("quest", { "errand" => { "name" => "An errand", "giver" => "vale:guard", "objectives" => ["collect:vale:token:2"], "rewards" => { "crowns" => 5 } } })
    records("trigger", { "bell" => { "on" => "enter", "attach" => ["room:vale:hall", "exit:vale:yard/north"], "do" => [{ "tell" => "The vale: quiet." }, { "give" => "vale:token" }] } })
    records("timer", { "drip" => { "every" => "1h", "do" => [{ "condition" => "wet", "scope" => "area:vale" }] } })
    geo = @world.geography
    geo.create("north", level: geo.levels[2], name: "The North")
    area("vale").parent = "north"
    geo.records["faction"] = { "millers" => { "name" => "The Millers" } }
    geo.terrains["marsh"] = { "name" => "Marsh", "movement_cost" => 3 }
    geo.dirty = true
    @world.geo_changed!
    rm("vale:lane").set_attr("terrain", "marsh")
    @engine.world_definitions_changed
  end

  def out(*what, **o) = @engine.exchange.export(what, **o)
  def importer = X::Importer.new(@engine)

  # Another game altogether.
  def elsewhere
    @engine.shutdown!
    @world = nil
    full_setup
    boot
    @l = @engine.logic
  end

  def test_a_whole_region_to_another_game_by_json_and_yaml
    furnish!
    doc = out("zone:north", "area:mill", "area:vale", "faction:millers", "world")
    text = X::Bundle.dump(doc, "json")
    yaml = X::Bundle.dump(doc, "yaml")
    refute_match(/secretbuilder|password|aria/i, text, "no accounts, no characters")
    assert_equal X::Bundle.parse(text), X::Bundle.parse(yaml)
    assert_equal 1, doc["schema"]
    assert_equal X::Bundle.summary(doc["content"])["areas"], doc["content"]["areas"].size
    before = JSON.parse(area("vale").definition_json).except(*X::Bundle::PRIVATE["area"])

    elsewhere
    assert_nil @world.areas["vale"]
    plan = importer.plan(X::Bundle.parse(yaml), by: "Mara")
    assert_empty plan.errors
    assert plan.ok?
    assert_nil @world.areas["vale"], "a plan changes nothing"
    undo = importer.apply!(plan, by: "Mara")
    assert_equal before, JSON.parse(area("vale").definition_json).except(*X::Bundle::PRIVATE["area"])
    assert_equal ["mara"], area("vale").builders
    assert_equal "mill:loft", rm("vale:hall").get_exit("up").to, "ways between areas that came together"
    assert_equal "vale:hall", rm("mill:loft").get_exit("down").to
    assert_equal "The North", @world.geography["north"].name
    assert_equal "The Millers", @world.geography.records.dig("faction", "millers", "name")
    assert @l.trigger("vale:bell")
    assert @l.timers["vale:drip"], "and the timer runs"
    c = staff
    assert_match(/The vale: quiet\./, type(c, "north"))
    assert_empty @world.integrity_report

    c.move_to(rm("vale:yard"))
    importer.undo!(undo, by: "Mara")
    assert_nil @world.areas["vale"]
    assert_nil @world.areas["mill"]
    assert_nil @world.geography["north"]
    assert_nil @l.trigger("vale:bell")
    assert_nil @l.timers["vale:drip"]
    assert c.room, "whoever was there is somewhere"
    assert_empty @world.integrity_report
    again = importer.plan(X::Bundle.parse(text), by: "Mara")
    importer.apply!(again, by: "Mara")
    assert rm("vale:yard")
  end

  def test_conflicts_skip_replace_and_other_names
    furnish!
    doc = out("area:vale", "area:mill", "zone:north", "world")
    rm("vale:yard").name = "Yard of old"
    area("vale").room_changed(rm("vale:yard"))
    plan = importer.plan(doc)
    refute plan.ok?
    assert_equal ["area vale"], plan.conflicts
    assert(plan.items.find { |i| i["what"] == "area vale" }["changes"].any? { |x| x.include?("vale:yard") })
    assert_raises(YamiMUD::ValidationError) { importer.apply!(plan, by: "Mara") }

    skip = importer.plan(doc, on_conflict: "skip")
    assert skip.ok?
    refute skip.changes?
    c = staff
    token = @world.spawn("vale:token", into: rm("vale:yard"))
    undo = importer.apply!(importer.plan(doc, on_conflict: "replace"), by: "Mara")
    assert_equal "Yard", rm("vale:yard").name
    assert_same rm("vale:yard"), c.room, "people and things stay where they are"
    assert_same rm("vale:yard"), token.location
    assert_includes area("vale").builders, "secretbuilder"
    importer.undo!(undo, by: "Mara")
    assert_equal "Yard of old", rm("vale:yard").name

    copy = importer.plan(out("area:vale"), names: { "vale" => "dale" })
    assert_empty copy.errors, copy.errors.inspect
    importer.apply!(copy, by: "Mara")
    assert_equal "dale:hall", rm("dale:yard").get_exit("north").to
    assert_equal "mill:loft", rm("dale:hall").get_exit("up").to, "what was not renamed is as it was"
    t = @l.trigger("dale:bell")
    assert_equal ["room:dale:hall", "exit:dale:yard/north"], t["attach"]
    assert_equal [{ "tell" => "The vale: quiet." }, { "give" => "dale:token" }], t["do"], "names are changed, words are not"
    assert_equal ["collect:dale:token:2"], area("dale").records["quest"]["errand"]["objectives"]
    assert_equal "area:dale", @l.timers["dale:drip"]["owner"]
    assert_raises(YamiMUD::ValidationError) { importer.plan(out("area:vale"), names: { "vale" => "Bad Name" }) }
  end

  def test_single_things_join_their_area
    furnish!
    doc = out("npc:vale:guard", "room:vale:shed", "quest:vale:errand")
    s = X::Bundle.summary(doc["content"])
    assert_equal [0, 1, 1, 1], s.values_at("areas", "parts", "rooms", "npcs")
    assert_equal({ "quest" => 1 }, s["records"])
    assert_includes doc["requires"]["refs"], "vale:token"
    @world.prototype("vale:guard").data["name"] = "somebody else"
    area("vale").dirty = true
    plan = importer.plan(doc, on_conflict: "replace")
    assert plan.ok?, plan.errors.inspect
    assert_equal %w[changed same same], plan.items.map { |i| i["state"] }.sort
    importer.apply!(plan, by: "Mara")
    assert_equal "a gate guard", @world.prototype("vale:guard").name
    assert rm("vale:lane"), "the rest of the area is as it was"
  end

  def test_what_is_not_valid_changes_nothing
    furnish!
    good = out("area:vale", "area:mill")
    elsewhere
    was = [@world.areas.keys.sort, JSON.generate(@world.geography.to_h)]
    broken = lambda do |&blk|
      d = JSON.parse(JSON.generate(good.except("checksum")))
      blk.call(d["content"])
      importer.plan(d)
    end
    plan = broken.call { |c| c["areas"].find { |a| a["key"] == "vale" }["rooms"].reject! { |r| r["id"] == "vale:shed" } }
    refute plan.ok?
    assert(plan.errors.any? { |e| e.include?("vale:shed") }, "a way that leads nowhere")
    plan = broken.call { |c| c["areas"].first["records"] = { "trigger" => { "x" => { "on" => "enter", "do" => [{ "system" => "ls" }] } } } }
    refute plan.ok?
    plan = broken.call { |c| c["records"] = { "no_such_kind" => { "x" => {} } } }
    refute plan.ok?
    plan = importer.plan(good)
    refute plan.ok?, "its zone is not here and not in the file"
    assert_raises(YamiMUD::ValidationError) { importer.apply!(plan, by: "Mara") }
    tampered = JSON.parse(JSON.generate(good))
    tampered["content"]["areas"].first["name"] = "Other"
    assert_match(/checksum/, assert_raises(YamiMUD::ValidationError) { importer.plan(tampered) }.message)
    assert_equal was, [@world.areas.keys.sort, JSON.generate(@world.geography.to_h)]
  end

  def test_a_failure_in_the_middle_puts_everything_back
    furnish!
    doc = out("zone:north", "area:vale", "area:mill", "world")
    elsewhere
    was = [@world.areas.keys.sort, JSON.generate(@world.geography.to_h.except("version"))]
    plan = importer.plan(doc)
    assert plan.ok?, plan.errors.inspect
    real = @world.method(:apply_area)
    calls = 0
    @world.define_singleton_method(:apply_area) { |a, **o| (calls += 1) == 3 ? raise("the disk is full") : real.call(a, **o) }
    e = assert_raises(YamiMUD::ValidationError) { importer.apply!(plan, by: "Mara") }
    assert_match(/put back/, e.message)
    assert_equal was, [@world.areas.keys.sort, JSON.generate(@world.geography.to_h.except("version"))]
    assert_empty @world.integrity_report
  end

  def test_files_that_are_not_what_they_should_be
    logic_boot
    bad = ["", "[]", "{}", "{\"format\":\"yamimud-content\"}", "--- !ruby/object:Object {}\n", "format: yamimud-content\nschema: 1\ncontent: &a\n  areas: *a\n", "{\"format\":\"yamimud-content\",\"schema\":99,\"content\":{}}",
           "{\"format\":\"yamimud-content\",\"schema\":1,\"content\":{\"areas\":[{\"key\":\"../x\"}]}}", "{\"format\":\"yamimud-content\",\"schema\":1,\"content\":{\"files\":{}}}", "#{'[' * 5000}#{']' * 5000}", "\xFF\xFE{",
           "{\"format\":\"yamimud-content\",\"schema\":1,\"content\":{\"areas\":[{\"key\":\"geography\"}]}}"]
    bad.each { |t| assert_raises(YamiMUD::ValidationError, t[0, 60].inspect) { X::Bundle.parse(t) } }
    ["../../etc/passwd", "/etc/passwd", "x/y", "nothing"].each { |n| assert_raises(YamiMUD::ValidationError) { @engine.exchange.read(n) } }
    assert_raises(YamiMUD::ValidationError) { @engine.exchange.write({}, "../x") }
    %w[area:nowhere planet:x pack:none npc:vale:nobody].each { |s| assert_raises(YamiMUD::ValidationError, s) { out(s) } }
  end

  def test_a_pack_goes_out_as_data_and_says_what_stays
    logic_boot("rule :calm, when: { flag: 'calm' }\ntrigger :bell, on: :enter, attach: 'area:vale', do: [{ tell: 'Ding.' }]\ntrigger(:code, on: :enter, attach: 'area:vale') { |_r, _a| nil }\ntimer :tick, every: '1h', script: 'x'\naction_script :x, do: [{ condition: 'x', scope: 'area:vale' }]")
    doc = out("pack:own")
    assert_equal({ "rule" => 1, "trigger" => 1, "timer" => 1, "action_script" => 1 }, X::Bundle.summary(doc["content"])["records"])
    assert(doc["left_out"].any? { |t| t.include?("trigger code") })
    refute_match(/\|_r, _a\|/, JSON.generate(doc))
    doc = out("pack:combat")
    assert_operator X::Bundle.summary(doc["content"])["records"]["combat_action"], :>, 5
    assert_operator X::Bundle.summary(doc["content"])["areas"], :>, 0
    elsewhere
    plan = importer.plan(doc)
    assert_empty plan.errors, plan.errors.first(5).inspect
  end

  def test_the_command_from_file_to_undo
    furnish!
    c = staff
    b = walker("Odo", "vale:yard")
    b.session.role = "builder"
    b.session.role = "builder"
    type(c, "content export area:vale and area:mill and zone:north and world as north yaml", wait: 0.5)
    assert_match(/Written to north\.yaml/, c.session.text)
    assert_match(/north\.yaml/, type(c, "content files"))
    assert_match(/not permitted/i, type(b, "content import 1"))
    assert_match(/administrator/, type(b, "content export world"))
    area("vale").builders << b.session.account.name.downcase
    assert_match(/Written to mine\.json/, type(b, "content export area:vale as mine", wait: 0.5))
    assert_match(/there is a file mine\.json already/, type(b, "content export area:vale as mine", wait: 0.5))
    assert_match(/Written to mine\.json/, type(c, "content export area:vale as mine", wait: 0.5))
    rm("vale:yard").name = "Changed"
    area("vale").room_changed(rm("vale:yard"))
    text = type(c, "content preview north", wait: 0.5)
    assert_match(/different area vale/, text)
    assert_match(/Look again with 'skip'/, text)
    text = type(c, "content preview north replace", wait: 0.5)
    n = text[/content import (\d+)/, 1] or flunk(text)
    assert_match(/This was import 1/, type(c, "content import #{n}"))
    assert_equal "Yard", rm("vale:yard").name
    assert_match(/north|vale/, type(c, "content imports"))
    assert_match(/taken back/, type(c, "content undo 1"))
    assert_equal "Changed", rm("vale:yard").name
    assert_match(/already/, type(c, "content undo 1"))
    @engine.save_all!
    assert @engine.exchange.log.first["undone"]
  end

  # The example of docs/EXCHANGE.md is a file that can be taken in.
  def test_the_example_in_the_document
    logic_boot
    make("mill:yard", [9, 9, 0])
    @engine.world_definitions_changed
    text = File.read(File.join(YamiMUD::ROOT, "docs", "EXCHANGE.md"), encoding: "utf-8")
    plan = importer.plan(X::Bundle.parse(text[/^```yaml\n(.*?)^```/m, 1]))
    assert_empty plan.errors
    importer.apply!(plan, by: "Aria")
    assert_equal({ "rule" => "miller" }, @l.defs.get("trigger", "mill:bell")["when"])
    c = walker("Aria", "vale:yard")
    c.reputation["millers"] = 100
    @world.place_character(c, rm("vale:hall"))
    @world.move_actor(c, rm("mill:yard"))
    assert_match(/The bell of the mill rings/, c.heard.join("\n"))
  end
end
