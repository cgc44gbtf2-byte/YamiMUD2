# frozen_string_literal: true

require_relative "../test_helper"

# (1.1.2) Every engine pack by itself with only what it needs (docs/PACKS.md),
# the smallest server, all of them, and the optional showcase: each clean
# under the strict content check, and each booting.
class TestPackLoading < Minitest::Test
  NEEDS = {
    "example" => %w[], "worldkit" => %w[], "rpg" => %w[], "resources" => %w[], "equipment" => %w[],
    "combat" => %w[rpg resources equipment],
    "vehicles" => %w[worldkit rpg resources equipment],
    "economy" => %w[equipment], "advancement" => %w[equipment], "appearance" => %w[equipment],
    "effects" => %w[equipment appearance],
    "ranks" => %w[equipment advancement],
    "skills" => %w[rpg resources equipment combat skill_combat],
    "skill_combat" => %w[rpg resources equipment combat],
    "ascension" => %w[equipment advancement appearance effects],
    "companions" => %w[worldkit rpg resources equipment vehicles],
    "parties" => %w[], "notes" => %w[],
    "extraction" => %w[worldkit equipment],
    "territory" => %w[worldkit], "property" => %w[equipment],
    "warfare" => %w[], "construction" => %w[], "achievements" => %w[]
  }.freeze
  CONFIGURED = YAML.load_file(File.join(YamiMUD::ROOT, "config", "yamimud.yml"))["game"]["content_packs"].freeze

  def in_order(packs) = CONFIGURED & packs

  def check!(packs)
    cfg = YamiMUD::Config.load(nil, root: YamiMUD::ROOT, overrides: { "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" },
                                                                        "logging" => { "enabled" => false } })
    c = YamiMUD::Content::Checker.new(cfg).run
    assert c.ok?(strict: true), "#{packs.join(', ')}:\n#{c.report}"
  end

  def boot!(packs)
    root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    engine = YamiMUD::Engine.new(build_config(root, "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true }))
    engine.boot!
    assert engine.world.room("sanctum:hall")
    yield engine if block_given?
  ensure
    engine&.shutdown!
  end

  def test_there_are_twenty_four_engine_packs_and_the_showcase
    assert_equal NEEDS.keys.sort + %w[showcase], CONFIGURED[..-2].sort + [CONFIGURED.last]
    assert_equal CONFIGURED.sort, Dir.children(File.join(YamiMUD::ROOT, "content")).sort
  end

  def test_each_pack_with_only_what_it_needs
    NEEDS.each { |pack, needs| check!(in_order([pack, *needs])) }
  end

  def test_each_pack_boots_beside_the_example
    NEEDS.each { |pack, needs| boot!(in_order(["example", pack, *needs])) }
  end

  def test_no_engine_pack_needs_the_showcase
    check!(CONFIGURED - %w[showcase])
    files = Dir[File.join(YamiMUD::ROOT, "{lib,content}", "**", "*.{rb,json}")].reject { |f| f.include?("/content/showcase/") }
    files.each { |f| refute_match(/showcase/, File.read(f, encoding: "utf-8"), f) }
  end

  def test_the_showcase_with_any_of_them
    check!(CONFIGURED)
    NEEDS.each { |pack, needs| check!(in_order(["example", "showcase", pack, *needs])) }
  end

  def test_the_example_alone_is_a_server
    boot!(%w[example]) do |e|
      assert_equal %w[sanctum:garden sanctum:hall sanctum:library], e.world.areas.values.flat_map { |a| a.rooms.keys }.sort
    end
  end

  def test_the_ready_made_configuration_is_strict_and_boots
    raw = YAML.load_file(File.join(YamiMUD::ROOT, "config", "yamimud.yml"))
    assert_equal true, raw["game"]["strict_content"]
    assert_equal "rounds", raw["combat"]["mode"]
    assert_equal [true, "127.0.0.1", false], [raw["studio"]["enabled"], raw["studio"]["host"], raw["studio"]["allow_remote"]]
    assert_equal [true, nil, false], raw["deployment"].values_at("enabled", "repository", "automatic_deploy")
    boot!(CONFIGURED) { |e| assert e.combat.enabled? }
  end
end
