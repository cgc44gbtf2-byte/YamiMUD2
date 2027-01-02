# frozen_string_literal: true

require_relative "support"

# Kinds of messages (1.1.9, docs/PRESENTATION.md#kinds-of-messages), over
# real connections: what is hidden, what never is, and what clients are told.
class TestMessageKinds < Minitest::Test
  include IntegrationHelpers

  def boot
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.mkdir_p(File.join(@root, "content", "own"))
    File.write(File.join(@root, "content", "own", "pack.rb"), <<~RUBY)
      message_category :rumors, name: "Rumors", doc: "what people whisper", priority: :low
      trigger :rumor, on: :say, attach: "area:sanctum", when: { compare: ["event.text", "has", "well"] }, do: [{ echo: "They say the well is dry.", kind: "rumors" }]
      trigger(:shake, on: :say, attach: "area:sanctum", when: { compare: ["event.text", "has", "shake"] }) { |run, api| api.broadcast(run.room, "The ground shakes!", kind: "environment", priority: "high") }
    RUBY
    start_engine(@root, { "game" => { "content_packs" => %w[example own], "start_room" => "sanctum:hall" }, "websocket" => { "enabled" => true, "port" => 0 } })
  end

  def enter(account, char, **opts)
    c = client(**opts)
    c.expect("Account name:")
    c.cmd(account, "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(char, "> ")
    c
  end

  # What one sees while the other does something.
  def seen(watcher, actor, line)
    watcher.drain
    actor.drain
    actor.cmd(line, "> ")
    watcher.drain(0.4)
  end

  def test_hidden_kinds_warnings_and_answers
    boot
    a = enter("one", "Aria")
    b = enter("two", "Boris")
    assert_match(/Rumors\s+shown/, a.cmd("messages", "> "))
    assert_match(/leaves/, seen(a, b, "east"))
    assert_match(/arrives/, seen(a, b, "west"))
    assert_match(/Movement messages are hidden now/, a.cmd("messages hide movement", "> "))
    refute_match(/leaves/, seen(a, b, "east"))
    refute_match(/arrives/, seen(a, b, "west"))
    assert_match(/Exits|exits/, a.cmd("east", "> "), "their own movement is an answer")
    a.cmd("west", "> ")
    a.cmd("messages hide rumors", "> ")
    a.cmd("messages hide environment", "> ")
    text = seen(a, b, "say the well, and a shake")
    refute_match(/They say the well is dry/, text)
    assert_match(/The ground shakes!/, text, "what matters is shown")
    assert_match(/Boris says/, text, "and what people say")
    assert_match(/always shown/, a.cmd("messages hide communication", "> "))
    assert_match(/They say the well is dry/, a.cmd("say the well", "> "), "an answer to what they did")
    assert_match(/You get every kind/, a.cmd("messages show all", "> "))
    assert_match(/leaves/, seen(a, b, "east"))
  end

  def test_marks_for_screen_readers
    boot
    a = enter("one", "Aria")
    b = enter("two", "Boris")
    a.cmd("messages marks on", "> ")
    assert_match(/\[Movement\] Boris leaves/, seen(a, b, "east"))
    refute_match(/\[Movement\]|\[Exploration\]/, a.cmd("look", "> "))
    a.cmd("messages marks off", "> ")
    refute_match(/\[Movement\]/, seen(a, b, "west"))
  end

  def test_what_clients_are_told
    boot
    a = enter("one", "Aria", mudlet: true, supports: ["Char 1", "Yami.Message 1"])
    b = enter("two", "Boris", mudlet: true)
    a.gmcp.clear
    b.gmcp.clear
    seen(a, b, "east")
    assert_includes a.gmcp, ["Yami.Message", { "cat" => "movement", "p" => "low" }]
    assert_empty(b.gmcp.select { |p, _| p == "Yami.Message" }, "only those who ask for it")
  end
end
