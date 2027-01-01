# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.4) What builders and packs say about maps: spaces, layers, markers,
# overlays, services and levels; where they come from; how they are checked;
# how they are saved; and what is drawn from them.
class TestMappingDefinitions < Minitest::Test
  include MappingSupport

  PACK = <<~RUBY
    world_level :sector, after: :galaxy, name: "Sector"
    map_layer :dreamscape, name: "The Dreaming", order: 90, color: "bmagenta"
    map_space :undercity, name: "The Undercity", layer: :subterranean, scale: "10 m", bounds: [-5, -5, -2, 5, 5, 0], floors: { "0" => "Upper tunnels", "-1" => "Drains" }, layers: %w[underwater]
    terrain(:reef) { name "Reef"; symbol "^"; color "cyan"; layer "underwater" }
    map_marker_type :shrine, name: "Shrine", symbol: "s", icon: "x", color: "bwhite", flags: %w[shrine]
    map_overlay :heat, name: "Heat", attribute: :temperature, ranges: [{ from: 0, label: "cool", color: "cyan" }, { from: 30, label: "hot", color: "red" }]
    map_overlay :names, name: "Names" do |room, character|
      room.name.start_with?("S") ? "S" : nil
    end
  RUBY

  def checks(a) = YamiMUD::Mapping::Checks.new(@world, @m.defs).area(a)
  def report(a) = YamiMUD::Building::Validator.new(@engine).validate(a)

  def boot_pack(extra = [], config = {}, source: PACK)
    pack("maps", source)
    boot(["maps", *extra], config)
  end

  # -- definitions ------------------------------------------------------------------------------

  def test_a_pack_declares_them_and_takes_them_with_it
    boot_pack
    assert_equal "The Undercity", @m.space("undercity").name
    assert_equal "Drains", @m.space("undercity").floor_name(-1)
    assert_equal %w[The\ Dreaming 90], [@m.layer("dreamscape").name, @m.layer("dreamscape")["order"].to_s]
    assert_includes @world.geography.levels, "sector"
    assert_equal @world.geography.levels.index("galaxy") + 1, @world.geography.levels.index("sector")
    assert_equal "shrine", @m.defs.flag_types["shrine"]
    make("vale:a", [0, 0, 0], flags: %w[shrine], attrs: { "terrain" => "reef", "temperature" => 35 })
    c = walker("Aria", "vale:a")
    assert_equal "underwater", @m.layer_id(rm("vale:a")), "a terrain's layer"
    assert_equal [%w[shrine A]], @m.markers_at(c, rm("vale:a")).map { |k| [k.kind, k.name] }
    heat = @m.overlay_payload(c, area("vale"), "heat")
    assert_equal [{ "l" => "hot", "c" => "red", "p" => "solid" }], heat["legend"]
    assert_equal({ num("vale:a").to_s => 0 }, heat["rooms"])
    assert_nil @m.overlay_value(c, rm("vale:a"), "names"), "a block may say nothing"
    @engine.loader.unload("maps")
    assert_nil @m.defs.space("undercity")
    refute_includes @world.geography.levels, "sector"
    assert_empty @m.markers_at(c, rm("vale:a"))
    refute(@m.overlays.any? { |o| o.id == "heat" })
  end

  # What docs/MAPPING.md shows can be copied into a pack as it is.
  def test_the_documents_examples_work
    text = File.read(File.join(YamiMUD::ROOT, "docs", "MAPPING.md"), encoding: "utf-8")[/^# Pack DSL\n\n```ruby\n(.*?)^```/m, 1]
    pack("maps", text)
    boot(["maps"], { "game" => { "strict_content" => false } })
    assert_empty @m.problems
    assert_equal "underwater", @world.terrain("reef").layer
    assert_equal 80, @m.defs.space("undercity")["env"]["oxygen"]
    assert_equal %w[tide corruption], @m.overlays.last(2).map(&:id)
    assert_equal ["The River Ferry"], @m.services.map(&:name)
    left = YamiMUD::Mapping::Checks.new(@world, @m.defs).definitions
    assert(left.all? { |_, t| t.include?("does not exist") }, "only its invented rooms are missing: #{left}")
  end

  def test_what_is_wrong_is_refused_with_its_reason
    s = YamiMUD::Mapping::Schema
    bad = lambda do |type, data, why|
      e = assert_raises(YamiMUD::ValidationError) { YamiMUD::Records.check(type, data) }
      assert_match why, e.message, "#{type} #{data}"
    end
    bad.call("map_space", { "bounds" => [1, 2, 3] }, /bounds/)
    bad.call("map_space", { "floors" => { "ground" => "x" } }, /not a floor number/)
    bad.call("map_layer", { "color" => "plaid" }, /color must be one of/)
    bad.call("map_marker_type", { "symbol" => "ab" }, /one printable character/)
    bad.call("map_marker_type", { "symbol" => "é" }, /ASCII/)
    bad.call("map_marker_type", { "icon" => "{" }, /printable/)
    bad.call("map_marker", { "room" => "a:b", "shown" => "nobody" }, /visited or everyone/)
    bad.call("map_overlay", { "attribute" => "luckiness" }, /does not exist/)
    bad.call("transport_service", { "stops" => %w[a:b] }, /at least two rooms/)
    bad.call("transport_service", { "stops" => %w[a:b a:c], "every" => 2 }, /at least 5 seconds/)
    bad.call("transport_service", { "stops" => %w[a:b a:c], "every" => 10, "boarding" => 20 }, /shorter than every/)
    bad.call("transport_service", { "stops" => %w[a:b a:c], "fare" => -1 }, /negative/)
    assert_equal({ "x" => [-1, 4], "y" => [2, 9] }, s.bounds([4, 2, -1, 9]))
  end

  def test_records_of_builders_come_after_packs_and_a_bad_one_harms_nothing
    boot_pack
    make("vale:a", [0, 0, 0])
    area("vale").records["map_space"] = { "undercity" => { "name" => "Below", "layer" => "subterranean" }, "broken" => { "bounds" => "x" } }
    area("vale").records["map_marker"] = { "oak" => { "name" => "The Oak", "kind" => "landmark", "room" => "vale:a" } }
    @m.definitions_changed!
    assert_equal "Below", @m.space("undercity").name
    assert_nil @m.defs.space("broken")
    assert(@m.problems.any? { |p| p.include?("broken") })
    c = walker("Aria", "vale:a")
    assert_equal ["The Oak"], @m.markers_at(c, rm("vale:a")).map(&:name)
  end

  # -- spaces and layers --------------------------------------------------------------------------

  def test_spaces_are_inherited_and_keep_coordinates_apart
    boot_pack
    make("vale:a", [1, 1, 0])
    make("vale:b", [1, 1, 0], attrs: { "map_space" => "undercity" })
    assert_equal rm("vale:a"), @world.room_at(@world.room_space(rm("vale:a")), [1, 1, 0])
    assert_equal rm("vale:b"), @world.room_at("undercity", [1, 1, 0])
    refute(checks(area("vale")).any? { |_, t| t.include?("same coordinates") })
    assert_equal %w[surface subterranean], [@m.layer_id(rm("vale:a")), @m.layer_id(rm("vale:b"))]
    # a zone may say it for all of its areas
    @world.geography.create("deeps", level: "region", name: "The Deeps")
    @world.geography["deeps"].replace_env("map_space" => "undercity")
    area("vale").parent = "deeps"
    @world.geo_changed!
    assert_equal "undercity", @world.room_space(rm("vale:a"))
    assert_equal %w[vale:a vale:b], [checks(area("vale")).find { |_, t| t.include?("same coordinates") }&.last.to_s.scan(/vale:[ab]/).sort].flatten
    area("vale").parent = nil
    @world.geo_changed!
    assert_equal rm("vale:a"), @world.room_at(@world.room_space(rm("vale:a")), [1, 1, 0]), "taken along, and back"
    assert_equal rm("vale:b"), @world.room_at("undercity", [1, 1, 0])
    rm("vale:b").set_attr("map_layer", "underwater")
    @world.geo_changed!
    assert_equal "underwater", @m.layer_id(rm("vale:b")), "the room's own word comes first"
  end

  def test_a_space_has_an_environment_that_its_rooms_can_change
    boot_pack(source: PACK + %(map_space :orbit, name: "Orbit", layer: :orbit, env: { gravity: 0, oxygen: 0, lighting: 5 }\n))
    make("sky:a", [0, 0, 0], attrs: { "map_space" => "orbit" })
    make("sky:hut", [1, 0, 0], attrs: { "map_space" => "orbit", "oxygen" => 100 })
    make("sky:ground", [0, 0, 0])
    assert_equal [0, 0, 5], @world.env(rm("sky:a")).values_at("gravity", "oxygen", "lighting")
    assert_equal [0, 100], @world.env(rm("sky:hut")).values_at("gravity", "oxygen")
    assert_nil @world.env(rm("sky:ground"))["gravity"]
    c = know(walker("Aria", "sky:a"), "sky:*")
    assert_equal "weightless", @m.overlay_payload(c, area("sky"), "gravity")["legend"].first["l"]
    # it changes with the definition
    area("sky").records["map_space"] = { "orbit" => { "name" => "Orbit", "env" => { "gravity" => 1 } } }
    @m.definitions_changed!
    assert_equal 1, @world.env(rm("sky:a"))["gravity"]
    e = assert_raises(YamiMUD::ValidationError) { YamiMUD::Records.check("map_space", { "env" => { "size" => "huge" } }) }
    assert_match(/cannot|not an attribute/, e.message)
    assert_raises(YamiMUD::ValidationError) { YamiMUD::Records.check("map_space", { "env" => { "oxygen" => 500 } }) }
  end

  # -- checks ------------------------------------------------------------------------------------

  def test_errors_warnings_and_notes
    boot_pack
    make("vale:a", [0, 0, 0])
    make("vale:b", [1, 0, 0])
    make("vale:c", [1, 0, 0])
    make("vale:d", [5, 3, 0])
    make("vale:e", [0, 9, 0], attrs: { "map_space" => "undercity" })
    make("vale:f", [0, 0, -2], attrs: { "map_space" => "undercity" })
    make("vale:g", [1, 0, -1], attrs: { "map_space" => "undercity", "map_layer" => "orbit" })
    join("vale:a", "west", "vale:b") # west leads east
    join("vale:a", "north", "vale:d") # crooked
    join("vale:d", "up", "vale:c", back: nil, flags: %w[one_way])
    f = checks(area("vale"))
    say = ->(sev) { f.select { |s, _| s == sev }.map(&:last) }
    assert_match(/vale:e: 0, 9, 0 is outside the bounds/, say.("error").join("\n"))
    assert_match(/vale:g: the map space undercity has no layer 'orbit' \(subterranean, underwater\)/, say.("error").join("\n"))
    assert_equal 2, say.("error").size
    assert_match(/vale:c: same coordinates as vale:b/, say.("warning").join("\n"))
    assert_match(/vale:a west: leads the other way/, say.("warning").join("\n"))
    assert_match(/vale:b east: leads the other way/, say.("warning").join("\n"))
    assert_match(/do not lead exactly where their direction points: vale:a north/, say.("note").join("\n"))
    assert_match(/up or down stay on their floor/, say.("note").join("\n"))
    assert_match(/floor -2 of undercity has no name/, say.("note").join("\n"))
    assert_match(/separate parts/, say.("note").join("\n"))
    # a maze is meant to be one
    area("vale").props["map"] = "irregular"
    refute(checks(area("vale")).any? { |s, t| s == "warning" && t.include?("other way") })
  end

  def test_only_errors_count_as_errors_and_notes_never_fail_strict_checks
    boot_pack
    street(3)
    make("vale:portal_room")
    @world.link(rm("vale:s1"), "portal", rm("vale:portal_room"))
    r = report(area("vale"))
    assert_empty r.errors
    make("vale:store")
    r = report(area("vale"))
    assert(r.warnings.any? { |w| w.include?("vale:store") }, "nothing leads to it")
    rm("vale:store").set_flag("isolated")
    refute(report(area("vale")).warnings.any? { |w| w.include?("vale:store") }, "which is meant")
  end

  def test_a_service_must_go_where_it_says
    boot_pack
    street(3)
    recs = { "ferry" => { "name" => "F", "kind" => "ferry", "stops" => %w[vale:s1 vale:s3 vale:nowhere] } }
    f = YamiMUD::Mapping::Checks.new(@world, @m.defs).record("transport_service", "ferry", YamiMUD::Mapping::Schema.check_record("transport_service", recs["ferry"].dup))
    t = f.map(&:last).join("\n")
    assert_match(/stop vale:nowhere does not exist/, t)
    assert_match(/vale:s1 has no way called 'ferry'/, t)
  end

  # -- saving --------------------------------------------------------------------------------------

  def test_what_is_new_is_saved_beside_what_1_1_3_reads
    boot_pack
    r = make("vale:a", [0, 0, 0], attrs: { "terrain" => "plains", "map_space" => "undercity", "map_layer" => "underwater", "water_depth" => 3 })
    saved = JSON.parse(JSON.generate(r.to_h))
    assert_equal %w[terrain], (saved["attrs"] || {}).keys, "1.1.3 refuses attributes it does not know"
    assert_equal({ "map_space" => "undercity", "map_layer" => "underwater", "water_depth" => 3 }, saved["map"])
    @engine.save_all!
    @engine.shutdown!
    boot(["maps"])
    back = rm("vale:a")
    assert_equal ["undercity", "underwater", 3, "plains"], back.attrs.values_at("map_space", "map_layer", "water_depth", "terrain")
    assert_equal back, @world.room_at("undercity", [0, 0, 0])
  end

  def test_zones_can_be_shipped_with_a_pack_once
    pack("maps", PACK)
    File.write(File.join(@root, "content", "maps", "geography.json"),
               JSON.generate("zones" => [{ "key" => "old_world", "level" => "world", "name" => "The Old World" }, { "key" => "the_reach", "level" => "region", "name" => "The Reach", "parent" => "old_world" }]))
    boot(["maps"])
    assert_equal "old_world", @world.geography["the_reach"].parent
    @world.geography["the_reach"].name = "The Far Reach"
    @world.geography.dirty = true if @world.geography.respond_to?(:dirty=)
    @engine.save_all!(full: true)
    @engine.shutdown!
    boot(["maps"])
    assert_equal "The Far Reach", @world.geography["the_reach"].name, "a builder's change is not taken back"
  end

  # -- drawing ----------------------------------------------------------------------------------------

  def test_the_text_map_in_its_styles_and_widths
    boot_pack
    make("vale:a", [0, 0, 0])
    make("vale:b", [1, 0, 0], flags: %w[bank])
    make("vale:c", [2, 0, 0])
    make("vale:d", [0, 1, 0])
    make("vale:e", [0, 0, 1])
    make("moor:x", [-1, 0, 0])
    join("vale:a", "east", "vale:b")
    join("vale:b", "east", "vale:c", back: nil, flags: %w[one_way])
    join("vale:a", "north", "vale:d", flags: %w[door closed])
    join("vale:a", "up", "vale:e")
    join("vale:a", "west", "moor:x")
    c = know(walker("Aria", "vale:a"), "vale:b", "vale:d", "moor:x")
    draw = ->(**o) { YamiMUD::ANSI.strip(YamiMUD::Mapping::Renderer.new(@world, mapping: @m, legend: true, **o).local_map(rm("vale:a"), viewer: c)) }
    t = draw.(style: "expanded")
    assert_match(/=+\[@\^--\[B\]--?>?\[\?\]/, t)
    assert_match(/\+/, t, "a closed door")
    assert_match(/up/, t)
    assert t.ascii_only?
    know(c, "vale:c")
    assert_match(/@-B>/, draw.(style: "compact"), "one way")
    assert_match(/→/, draw.(style: "expanded", unicode: true))
    assert_operator draw.(style: "expanded", width: 24).lines.map { |l| l.chomp.size }.max, :<=, 24
    words = @m.around_text(c, style: "text")
    assert_match(/North: D \(closed door\)/, YamiMUD::ANSI.strip(words))
    assert_match(/East: B \(bank\)/, YamiMUD::ANSI.strip(words))
    assert_match(/West: X \(in Moor\)/, YamiMUD::ANSI.strip(words))
  end

  def test_a_room_that_finds_its_place_taken_is_still_drawn
    boot_pack
    make("vale:a", [0, 0, 0])
    %w[b c d e].each { |k| make("vale:#{k}") }
    join("vale:a", "east", "vale:b", back: nil)
    join("vale:b", "west", "vale:c", back: nil) # not back to a: another room
    join("vale:c", "north", "vale:d", back: nil)
    c = know(walker("Aria", "vale:a"), "vale:b", "vale:c", "vale:d")
    t = YamiMUD::ANSI.strip(YamiMUD::Mapping::Renderer.new(@world, mapping: @m).local_map(rm("vale:a"), viewer: c))
    assert_match(/Not in their true place, for want of room: C/, t)
    assert_equal 4, @m.layout_of(c, area("vale")).pos.size
  end
end
