# frozen_string_literal: true

require "open3"
require_relative "../test_helper"
require_relative "test_studio"

# (1.1.9) The Studio's pages for triggers, rules and timers, for the engine,
# and for content as files, over real HTTP; and in a real browser.
class TestLogicStudio < Minitest::Test
  include IntegrationHelpers

  Client = TestStudio::Client
  PACKS = %w[example worldkit rpg resources equipment combat own].freeze
  SCRIPT = File.join(YamiMUD::ROOT, "test", "webclient", "studio_logic.js")
  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }
  OWN = <<~RUBY
    rule :guest, when: { any: [{ flag: "member" }, { compare: ["stat.strength", ">=", 5000] }] }, why: "being a member"
    trigger :bell, on: :enter, attach: "room:sanctum:garden", do: [{ tell: "A bell rings." }]
    timer :tick, every: "1h", do: [{ condition: "x", scope: "area:sanctum" }]
  RUBY

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    write(OWN)
    start_engine(@root, { "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" }, "studio" => { "enabled" => true, "port" => 0 } }) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Ada", "secret123", role: "admin")
      e.accounts.create("Bob", "secret123", role: "builder")
      e.accounts.create("Pat", "secret123")
    end
    on_loop { @engine.world.areas["armory"].builders << "bob" }
    @port = @engine.studio.port
    @o = staff("Owner")
  end

  def write(src) = FileUtils.mkdir_p(File.join(@root, "content", "own")) && File.write(File.join(@root, "content", "own", "pack.rb"), src)
  def staff(name) = Client.new(@port).tap { |c| c.ok!(c.login(name, "secret123")) }
  def get(path, c = @o, **o) = c.ok!(c.get("/api/#{path}", o.transform_keys(&:to_s)))
  def post(path, c = @o, **o) = c.ok!(c.post("/api/#{path}", o.transform_keys(&:to_s)))

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; [yield]; rescue StandardError => e; e; end) })
    r = q.pop
    r.is_a?(Array) ? r.first : raise(r)
  end

  def test_a_trigger_from_the_editor_to_the_game
    d = get("logic/defs")
    assert(d["live"]["trigger"].any? { |t| t["key"] == "bell" && t["origin"] == "pack:own" })
    w = get("logic/words")
    assert(w["events"].any? { |e| e["name"] == "before_move" && e["before"] })
    assert(w["actions"].any? { |a| a["name"] == "give" })
    good = { "on" => "enter", "attach" => ["room:sanctum:garden"], "when" => { "rule" => "guest" }, "do" => [{ "tell" => "Welcome." }], "failure" => "Not for you." }
    r = post("logic/check", type: "trigger", where: "sanctum", data: good)
    assert_equal [true, "the rule guest"], r.values_at("ok", "asks")
    { { "on" => "sneeze" } => /sneeze/, { "do" => [{ "eval" => "exit" }] } => /eval/, { "attach" => ["world"] } => /area/, { "when" => { "compare" => ["a"] } } => /left, operator, right/ }.each do |change, why|
      r = post("logic/check", type: "trigger", where: "sanctum", data: good.merge(change))
      refute r["ok"]
      assert_match why, r["error"]
    end
    assert_match(/flagg/, post("logic/check", type: "trigger", where: "sanctum", data: good.merge("when" => { "flagg" => "x" }))["warnings"].join)
    post("record/create", type: "trigger", id: "greet", where: "sanctum", data: good)
    d = get("logic/defs")
    assert(d["draft"]["trigger"].any? { |t| t["key"] == "sanctum:greet" })
    refute(d["live"]["trigger"].any? { |t| t["key"] == "sanctum:greet" }, "a draft is not live")
    post("record/create", type: "trigger", id: "broken", where: "sanctum", data: good.merge("do" => [{ "script" => "nothing_there" }]))
    assert(get("logic/defs")["draft"]["problems"].any? { |x| x.include?("nothing_there") }, "a missing dependency is said")
    post("record/delete", type: "trigger", id: "broken", where: "sanctum")
    post("draft/publish", area: "sanctum")
    c = new_player("Mara", "Mara")
    c.cmd("east", "Not for you.")
    on_loop { @engine.world.character("Mara").set_flag("member") }
    c.cmd("west", "Hall of Arrival")
    c.cmd("east", "Welcome.")
    j = get("logic/journal", name: "sanctum:greet")["rows"]
    assert_equal %w[ran condition], j.map { |x| x["result"] }
    refute_match(/Mara says/, JSON.generate(j))
    post("logic/switch", trigger: "sanctum:greet", on: false)
    c.cmd("west", "Hall of Arrival")
    c.drain(0.3)
    c.send_line("east")
    refute_match(/Welcome\./, c.drain(0.6))
  end

  def test_the_preview_changes_nothing
    c = new_player("Mara", "Mara")
    r = post("logic/preview", who: "Mara", when: { "rule" => "guest" }, do: [{ "flag" => "member" }, { "tell" => "Hello." }], else: [{ "tell" => "No." }])
    assert_equal [false, ["tell: No."]], r.values_at("met", "would")
    assert_equal "the rule guest", r["parts"].first["text"]
    r = post("logic/preview", who: "Mara", when: { "always" => true }, do: [{ "flag" => "member" }, { "take" => "armory:steel_sword" }])
    assert_match(/missing/, r["refused"])
    on_loop { refute @engine.world.character("Mara").flag?("member") }
    assert_equal 403, staff("Bob").post("/api/logic/preview", { "who" => "Mara", "when" => { "flag" => "x" } })[0].to_i, "a player is an administrator's business"
    assert c
  end

  def test_who_may_do_what
    b = staff("Bob")
    assert_equal 403, b.post("/api/logic/switch", { "trigger" => "bell", "on" => false })[0].to_i
    assert_equal 403, b.post("/api/logic/timer", { "name" => "tick", "do" => "stop" })[0].to_i
    assert_equal 403, b.get("/api/engine/state")[0].to_i
    assert_equal 403, b.post("/api/exchange/plan", { "text" => "{}" })[0].to_i
    assert_equal 403, b.post("/api/exchange/export", { "what" => ["world"] })[0].to_i
    assert_equal 403, b.post("/api/exchange/export", { "what" => ["area:sanctum"] })[0].to_i
    assert_equal "area:armory", post("exchange/export", b, what: ["area:armory"])["text"][/"name": "(area:armory)"/, 1]
    assert_equal 403, staff("Ada").post("/api/exchange/reload", { "pack" => "own", "parts" => ["triggers"] })[0].to_i
    assert_equal 403, Client.new(@port).then { |c| c.login("Pat", "secret123"); c.get("/api/logic/defs")[0].to_i.then { |s| s == 401 ? 403 : s } }
    d = get("logic/defs", b)
    assert(d["live"]["trigger"].any? { |t| t["key"] == "bell" })
  end

  def test_timers_and_the_engines_pages
    t = get("logic/timers")["items"].find { |x| x["name"] == "tick" }
    assert_equal "running", t["state"]
    assert_equal "suspended", post("logic/timer", name: "tick", do: "suspend")["timer"]["state"]
    assert_equal "running", post("logic/timer", name: "tick", do: "resume")["timer"]["state"]
    new_player("Mara", "Mara")
    s = get("engine/state", page: "health,memory,objects,timers,events,storage,network")
    assert(s["health"]["rows"].all? { |r| r.size == 3 })
    assert_operator s["memory"]["rss_mb"], :>, 10
    assert_equal 1, s["objects"]["characters"]
    conn = s["network"]["connections"].find { |x| x["who"] == "Mara" }
    assert_equal conn["id"], get("engine/connection", id: conn["id"])["id"]
    assert(get("engine/event", event: "actor_entered")["handlers"].any?)
    post("engine/events", do: "measure")
    assert get("engine/state", page: "events")["events"]["probe"]["on"]
    post("engine/events", do: "stop")
    name = post("engine/snapshot")["name"]
    assert_kind_of Array, get("engine/compare", from: name)["rows"]
    assert_kind_of Array, post("engine/diagnostics", deep: true)["findings"]
    assert_equal 422, @o.post("/api/engine/diagnostics", { "deep" => true })[0].to_i, "not again at once"
  end

  def test_content_out_and_in_again
    r = post("exchange/export", what: ["area:sanctum"], format: "yaml")
    assert_match(/\Aformat: yamimud-content|\A---\nformat: yamimud-content/, r["text"])
    half = r["text"].size / 2
    post("exchange/upload", id: "u1", part: 0, of: 2, text: r["text"][0, half])
    post("exchange/upload", id: "u1", part: 1, of: 2, text: r["text"][half..])
    plan = post("exchange/plan", upload: "u1")
    assert_equal [true, false], plan.values_at("ok", "changes")
    plan = post("exchange/plan", upload: "u1", names: { "sanctum" => "temple" })
    assert plan["ok"], plan["errors"].inspect
    id = post("exchange/import", number: plan["number"])["import"]
    assert(on_loop { @engine.world.room("temple:hall") })
    assert_equal 404, @o.post("/api/exchange/plan", { "upload" => "other" })[0].to_i
    st = get("exchange/state")
    assert_equal ["temple"], st["imports"].first["areas"]
    assert_equal 422, @o.post("/api/exchange/import", { "number" => plan["number"] })[0].to_i, "a plan is carried out once"
    post("exchange/undo", id: id)
    assert_nil(on_loop { @engine.world.areas["temple"] })
    u = get("exchange/uses", kind: "room", id: "sanctum:garden")
    assert_includes u["users"], "room sanctum:hall"
    assert(u["users"].none? { |x| x.include?("room sanctum:garden") && x != "room sanctum:garden" })
  end

  def test_parts_of_a_pack
    write(OWN.sub("A bell rings.", "A new bell rings."))
    r = post("exchange/reload", pack: "own", parts: ["triggers"])
    assert_equal [{ "part" => "triggers", "how" => "changed", "what" => "trigger bell" }], r["changes"]
    refute r["applied"]
    assert post("exchange/reload", pack: "own", parts: ["triggers"], apply: true)["applied"]
    c = new_player("Mara", "Mara")
    c.cmd("east", "A new bell rings")
  end

  def test_the_pages_in_a_browser
    env = { "NODE_PATH" => [ENV["NODE_PATH"], "/opt/npm-tools/node_modules"].compact.join(":") }
    skip "Node.js with Playwright is not installed" unless NODE && Open3.capture2(env, NODE, SCRIPT, "available").first == "yes"

    out, err, st = Open3.capture3(env, NODE, SCRIPT, "run", "http://127.0.0.1:#{@port}/")
    skip "Playwright has no browser installed" if err.include?("Executable doesn't exist")
    assert st.success?, err
    r = JSON.parse(out)
    assert_empty r["errors"]
    assert_match(/bell.*pack:own/m, r["triggers"])
    assert_match(/before|refuse/, r["event_help"])
    assert_match(/In order\. It asks for:.*trusted/m, r["checked"])
    assert_match(/luck\.total.*cannot be read/, r["wrong"])
    assert_equal({ "on" => "before_move", "attach" => ["exit:sanctum:hall/east"], "when" => { "any" => [{ "flag" => "trusted" }, { "compare" => ["stat.strength", ">=", 20] }] }, "do" => [{ "tell" => "You may pass." }], "refuse" => true, "failure" => "Stop." }, r["saved"])
    assert_match(/yes|no/, r["tried"])
    assert_match(/tick.*running/m, r["timers"])
    assert_match(/before_move/, r["words"])
    assert_match(/game loop.*good/m, r["health"])
    assert_match(/memory of the process/, r["memory"])
    assert_match(/handlers for/, r["events"])
    assert_match(/found|warning|note/, r["diagnostics"])
    assert_match(/rooms/, r["exported"])
    assert_match(/new/i, r["planned"])
    assert_match(/taken back|Take back/, r["imports"])
    assert_match(/room sanctum:hall/, r["uses"])
    assert_match(/Nothing has changed in the files/, r["reload"])
  end
end
