# frozen_string_literal: true

require_relative "support"

# (1.1.8) The process that plays the Studio's previews and simulations may be
# busy, stuck or gone. The game never waits for it, everybody who asked gets an
# answer, and nothing of it stays on the disk.
class TestSimulationWorker < Minitest::Test
  include IntegrationHelpers

  Worker = YamiMUD::Combat::Simulation::Worker

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @before = folders
    start_engine(@root, "game" => { "content_packs" => %w[example rpg resources equipment combat] })
  end

  def folders = Dir[File.join(Dir.tmpdir, "yamimud-sim*")]

  # On the game's loop, as the Studio asks; how long the loop took over it.
  def on_loop
    q = Queue.new
    @engine.completions.push(lambda do
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      r = begin
        yield
      rescue StandardError => e
        e
      end
      q << [r, Process.clock_gettime(Process::CLOCK_MONOTONIC) - t]
    end)
    q.pop
  end

  def gone(pid, seconds = 10)
    Timeout.timeout(seconds) { sleep 0.05 while File.exist?("/proc/#{pid}") }
    true
  end

  BUSY = { "scenario" => "equal_duel", "battles" => 100_000 }.freeze

  def test_the_game_does_not_wait_for_a_busy_simulator
    answers = Queue.new
    w = Worker.new(@engine, limit: 4)
    _, took = on_loop { w.request("simulate", BUSY) { |r, e| answers << [:first, r, e] } }
    assert_operator took, :<, 3
    sleep 2 # (it is at work)
    big = { "attacker" => { "stats" => { "strength" => 20 }, "note" => "x" * 60_000 } }
    15.times do |i|
      r, took = on_loop { w.request("attack", big) { |res, e| answers << [i, res, e] } }
      assert_kind_of Integer, r
      assert_operator took, :<, 1, "request #{i}: more than the pipe holds, and nobody reads it"
    end
    r, = on_loop { w.request("attack", big) { |*| flunk } }
    assert_kind_of YamiMUD::ValidationError, r
    assert_match(/busy/, r.message)
    pid = w.instance_variable_get(:@pid)
    got = Timeout.timeout(20) { Array.new(16) { answers.pop } }
    assert_match(/longer than 4 seconds/, got.first[2])
    assert(got.all? { |_, res, e| res.nil? && e }, "everybody hears of it")
    assert gone(pid)
    r, = on_loop { w.request("scenarios", {}) { |res, e| answers << [:again, res, e] } }
    assert_kind_of Integer, r
    _, res, e = Timeout.timeout(20) { answers.pop }
    assert_nil e
    assert_kind_of Array, res, "the next request has a new one"
    on_loop { w.stop(wait: true) }
    assert_empty folders - @before
  end

  # A server that is killed leaves no simulation running.
  def test_it_ends_with_the_server_it_works_for
    rd, wr = IO.pipe
    server = fork do
      rd.close
      dir = Dir.mktmpdir("yamimud-sim")
      me = Process.pid
      child = fork do
        YamiMUD::Combat::Simulation.end_with_parent!(me, dir)
        sleep 60
      end
      wr.puts child, dir
      wr.close
      sleep 60
    end
    wr.close
    child = rd.gets.to_i
    dir = rd.gets.chomp
    sleep 0.3
    Process.kill("KILL", server)
    Process.wait(server)
    assert gone(child)
    refute Dir.exist?(dir)
  end

  def test_who_asked_is_told_when_the_simulator_dies
    answers = Queue.new
    w = Worker.new(@engine)
    on_loop { w.request("simulate", BUSY) { |r, e| answers << [r, e] } }
    sleep 1
    Process.kill("KILL", w.instance_variable_get(:@pid))
    r, e = Timeout.timeout(10) { answers.pop }
    assert_nil r
    assert_match(/stopped before/, e)
    on_loop { w.stop(wait: true) }
    assert_empty folders - @before
  end
end
