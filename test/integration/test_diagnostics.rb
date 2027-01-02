# frozen_string_literal: true

require_relative "support"

# The `engine` command over real connections (1.1.9, docs/OPERATIONS.md#diagnostics).
class TestDiagnostics < Minitest::Test
  include IntegrationHelpers

  def boot
    expect_swallowed(/a bug/)
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.mkdir_p(File.join(@root, "content", "own"))
    File.write(File.join(@root, "content", "own", "pack.rb"), <<~RUBY)
      on(:said) { |_e, _api| raise "a bug" }
      on(:before_move, priority: 7) { |e, _api| e.cancel!("The way is blocked.") if e[:actor].flag?("stuck") }
      trigger :bell, on: :say, attach: "area:sanctum", do: [{ echo: "Ding." }]
      timer :tick, every: "1h", do: [{ condition: "x", scope: "area:sanctum" }]
    RUBY
    start_engine(@root, { "game" => { "content_packs" => %w[example own], "start_room" => "sanctum:hall" } })
  end

  # On the game loop, as everything else.
  def in_world(&block)
    q = Queue.new
    @engine.completions.push(-> { q << (begin; [block.call]; rescue StandardError => e; e; end) })
    r = Timeout.timeout(10) { q.pop }
    r.is_a?(Array) ? r.first : raise(r)
  end

  def enter(account, char)
    c = client
    c.expect("Account name:")
    c.cmd(account, "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(char, "> ")
    c
  end

  def role!(name, role) = in_world { @engine.sessions.values.find { |s| s.account&.name == name }.account.role = role }

  def test_pages_and_who_may_see_them
    boot
    c = enter("staff", "Mara")
    o = enter("player", "Odo")
    refute_match(/Engine/, o.cmd("engine", "> "))
    role!("staff", "admin")
    text = c.cmd("engine", "> ")
    ["game loop", "memory", "storage", "network", "events", "triggers and timers", "tasks"].each { |w| assert_includes text, w }
    assert_match(/Ruby's heap/, c.cmd("engine memory", "> "))
    assert_match(/characters\s+2/, c.cmd("engine objects", "> "))
    assert_match(/tasks wait/, c.cmd("engine timers", "> "))
    assert_match(/waiting jobs/, c.cmd("engine storage", "> "))
    assert_match(/Mara/, c.cmd("engine network", "> "))
    one = c.cmd("engine network odo", "> ")
    assert_match(/received/, one)
    assert_match(/server options/, one)
    refute_match(/secret123/, one)
    assert_match(/There is: health/, c.cmd("engine nonsense", "> "))
  end

  def test_events_handlers_measuring_and_handlers_that_were_switched_off
    boot
    c = enter("staff", "Mara")
    role!("staff", "admin")
    text = c.cmd("engine events before_move", "> ")
    assert_match(/7\s+pack:own/, text)
    c.cmd("engine events measure", "> ")
    12.times { c.cmd("say hello there", "> ") }
    in_world { @engine.world.character("Mara").set_flag("stuck") }
    c.cmd("north", "> ")
    top = c.cmd("engine events top", "> ")
    assert_match(/said/, top)
    assert_match(/logic_said/, top)
    text = c.cmd("engine events", "> ")
    assert_match(/Switched off after failures/, text)
    assert_match(/1\. said \(pack:own\): RuntimeError: a bug/, text)
    found = c.cmd("engine diagnostics", "> ")
    assert_match(/handler of pack:own for said was switched off/, found)
    assert_match(/is on again/, c.cmd("engine events enable 1", "> "))
    assert_empty(in_world { @engine.events.disabled })
    c.cmd("engine events stop", "> ")
    assert_nil(in_world { @engine.events.probe })
  end

  def test_tracing_events_never_shows_words
    boot
    c = enter("staff", "Mara")
    o = enter("player", "Odo")
    role!("staff", "admin")
    c.cmd("engine events trace said", "> ")
    o.cmd("say my secret plan", "> ")
    c.expect("[events] said (")
    log = c.cmd("engine events log", "> ")
    assert_match(/said \(actor Odo/, log)
    refute_match(/secret plan/, log)
    c.cmd("engine events stop", "> ")
  end

  def test_network_trace_shows_sizes_and_negotiation_but_no_words
    boot
    c = enter("staff", "Mara")
    o = enter("player", "Odo")
    role!("staff", "admin")
    c.cmd("engine network trace odo", "> ")
    o.send_raw([255, 253, 69].pack("C*")) # DO MSDP
    c.expect("[gmcp Odo] received telnet DO MSDP")
    o.cmd("say my secret plan", "> ")
    c.expect("[gmcp Odo] received a line of 18 characters")
    refute_match(/secret plan/, c.log.lines.grep(/\[gmcp/).join)
    o.send_raw([255, 250, 201].pack("C*") + "Core.Hello {not json".b + [255, 240].pack("C*"))
    o.cmd("look", "> ")
    c.cmd("engine network stop", "> ")
    assert_match(/GMCP that is not JSON 1/, c.cmd("engine network odo", "> "))
    assert_nil(in_world { @engine.sessions.values.find { |s| s.character&.name == "Odo" }.connection.tap })
  end

  def test_snapshots_comparing_and_deep_inspection
    boot
    c = enter("staff", "Mara")
    role!("staff", "admin")
    assert_match(/Kept as before/, c.cmd("engine snapshot before", "> "))
    o = enter("player", "Odo")
    text = c.cmd("engine compare before", "> ")
    assert_match(/characters\s+1\s+2\s+\+1/, text)
    o.close
    assert_match(/There is no snapshot nothing/, c.cmd("engine compare nothing", "> "))
    c.cmd("engine diagnostics deep", "> ")
    assert_match(/can be done again in \d+ seconds/, c.cmd("engine diagnostics deep", "> "))
    in_world do
      gone = @engine.world.spawn(@engine.world.areas["sanctum"].prototypes.values.find { |p| p.kind == "item" }.id, into: @engine.world.room("sanctum:hall"))
      @engine.world.destroy(gone)
      @engine.scheduler.after(1000, owner: gone, name: "left over") { nil }
      @engine.events.subscribe(:said, owner: :"pack:gone") { |_e| nil }
      @engine.events.subscribe(:moved, owner: gone) { |_e| nil }
    end
    found = c.cmd("engine diagnostics", "> ")
    assert_match(/a handler of pack:gone, which is not there, hears said/, found)
    assert_match(/a task of something that is gone: left over/, found)
  end
end
