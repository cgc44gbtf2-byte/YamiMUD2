# frozen_string_literal: true

require_relative "../test_helper"

class TestHardeningSecurity < Minitest::Test
  include YamiMUD

  def teardown
    Faults.clear!
    Security::Guard.uninstall
    super
  end

  # -- passwords ----------------------------------------------------------

  def test_scrypt_and_legacy_pbkdf2
    policy = Password::Policy.new(algorithm: "scrypt", scrypt_n: 1024, scrypt_r: 8, scrypt_p: 1, pbkdf2_iterations: 1000)
    h = Password.create_with(policy, "hunter22")
    assert h.start_with?("scrypt$1024$8$1$")
    assert Password.verify("hunter22", h)
    refute Password.verify("hunter23", h)
    legacy = Password.create("hunter22", iterations: 1000)
    assert Password.verify("hunter22", legacy)
    assert Password.needs_rehash?(legacy, policy), "pbkdf2 upgraded to scrypt"
    refute Password.needs_rehash?(h, policy)
    assert Password.needs_rehash?(h, policy.dup.tap { |p| p.scrypt_n = 2048 })
    refute Password.verify("x", "scrypt$#{2**24}$8$1$AAAA$AAAA"), "absurd stored cost refused"
    refute Password.verify("x" * 300, h), "over-long passwords rejected"
  end

  def test_hash_pool_runs_in_worker_processes_and_survives_worker_death
    completions = Completions.new
    pool = Security::HashPool.new(size: 1, completions: completions).start
    policy = Password::Policy.new(algorithm: "scrypt", scrypt_n: 1024, scrypt_r: 8, scrypt_p: 1, pbkdf2_iterations: 1000)
    digest = nil
    pool.hash("pw123456", policy) { |d| digest = d }
    wait_for(completions) { digest }
    assert Password.verify("pw123456", digest)

    old_pid = pool.workers.first.pid
    Process.kill("KILL", old_pid)
    ok = nil
    pool.verify("pw123456", digest) { |r| ok = r }
    wait_for(completions) { !ok.nil? }
    assert_equal true, ok
    refute_equal old_pid, pool.workers.first.pid, "worker replaced"
  ensure
    pool&.stop
  end

  # Copyover stops the hash workers before exec (left running they became
  # zombies or orphans each time); if the exec fails, a new pool takes over.
  def test_copyover_stops_hash_workers_and_a_failed_exec_restarts_them
    root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    engine = Engine.new(build_config(root, { "security" => { "hash_workers" => 2, "hash_backend" => "fork" } })).boot!
    old = engine.hash_pool.workers.map(&:pid)
    assert_equal 2, old.size
    engine.prepare_for_exec
    old.each do |pid|
      # Already waited for by the pool: not our child any more (no zombie).
      assert_raises(Errno::ECHILD, "worker #{pid} stopped and reaped") { Process.waitpid(pid, Process::WNOHANG) }
    end
    engine.after_failed_exec # exec failed: the server goes on
    fresh = engine.hash_pool.workers.map(&:pid)
    assert_equal 2, fresh.size
    assert_empty fresh & old
    policy = Password::Policy.new(algorithm: "scrypt", scrypt_n: 1024, scrypt_r: 8, scrypt_p: 1, pbkdf2_iterations: 1000)
    digest = nil
    engine.hash_pool.hash("pw123456", policy) { |d| digest = d }
    wait_for(engine.completions) { digest }
    assert Password.verify("pw123456", digest), "logins still work"
  ensure
    engine&.shutdown!
  end

  # (1.0.32) One that doesn't act on TERM (only just started, on a busy
  # machine) is killed and waited for, never left behind.
  def test_a_worker_that_ignores_term_is_still_reaped
    pool = Security::HashPool.new(size: 1, completions: Completions.new)
    ready_r, ready_w = IO.pipe
    pid = fork do
      Signal.trap("TERM", "IGNORE")
      ready_w.write("x")
      sleep 60
      exit!(0)
    end
    ready_r.read(1)
    ends = IO.pipe
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    pool.send(:shutdown_worker, Security::HashPool::Worker.new(pid, ends[1], ends[0]))
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - t, :<, 5
    assert_raises(Errno::ECHILD) { Process.waitpid(pid, Process::WNOHANG) }
  end

  def wait_for(completions, timeout = 10)
    deadline = Time.now + timeout
    until yield
      raise "timeout" if Time.now > deadline

      completions.io.wait_readable(0.1)
      completions.drain
    end
  end

  # -- rate limiting --------------------------------------------------------

  def test_rate_limiter
    now = 0.0
    rl = Security::RateLimiter.new(clock: -> { now }, connections_per_minute: 3, ip_failures: 4, account_failures: 2,
                                   account_lock_base: 10)
    3.times { assert rl.allow_connection?("1.1.1.1") }
    refute rl.allow_connection?("1.1.1.1")
    assert rl.allow_connection?("2.2.2.2")
    now += 61
    assert rl.allow_connection?("1.1.1.1")

    rl.login_failed(ip: "1.1.1.1", account: "Alice")
    assert_nil rl.login_blocked(ip: "1.1.1.1", account: "alice")
    rl.login_failed(ip: "3.3.3.3", account: "Alice")
    assert_equal 10, rl.login_blocked(ip: "9.9.9.9", account: "alice"), "account locked from any address"
    now += 11
    assert_nil rl.login_blocked(ip: "9.9.9.9", account: "alice")
    rl.login_failed(ip: "3.3.3.3", account: "Alice")
    assert_equal 20, rl.login_blocked(ip: "9.9.9.9", account: "alice"), "exponential back-off"
    rl.login_succeeded(ip: "9.9.9.9", account: "alice")
    assert_nil rl.login_blocked(ip: "9.9.9.9", account: "alice")

    4.times { |i| rl.login_failed(ip: "5.5.5.5", account: "user#{i}") }
    assert rl.login_blocked(ip: "5.5.5.5", account: "someone_else"), "IP blocked after spraying accounts"
  end

  # (1.1.8) A name is counted whether or not there is such an account: what is
  # remembered about names has an end, in time, in number and in length.
  def test_names_that_failed_are_forgotten
    now = 0.0
    rl = Security::RateLimiter.new(clock: -> { now }, ip_failures: 10**9, account_failures: 3, account_lock_base: 10)
    2.times { rl.login_failed(ip: "1.1.1.1", account: "Alice") }
    now += Security::RateLimiter::ACCOUNT_MEMORY - 60
    rl.prune!
    assert_equal 1, rl.sizes["accounts"], "a day is not over"
    saved = rl.to_h
    rl.login_failed(ip: "1.1.1.1", account: "alice")
    assert_equal 10, rl.login_blocked(ip: "2.2.2.2", account: "ALICE"), "the third failure within the day locks"
    now += Security::RateLimiter::ACCOUNT_MEMORY + 60
    rl.prune!
    assert_equal 0, rl.sizes["accounts"]
    # across a restart the time counts on
    later = Security::RateLimiter.new(clock: -> { 50.0 }, account_failures: 3, account_lock_base: 10).restore(JSON.parse(JSON.generate(saved)), elapsed: 10)
    later.prune!
    assert_equal 1, later.sizes["accounts"]
    gone = Security::RateLimiter.new(clock: -> { 50.0 }).restore(JSON.parse(JSON.generate(saved)), elapsed: 120)
    gone.prune!
    assert_equal 0, gone.sizes["accounts"]
    # a file written before 1.1.8 has no times: kept as if just failed
    old = Security::RateLimiter.new(clock: -> { 50.0 }, account_failures: 3, account_lock_base: 10).restore(saved.except("account_failed_ago"))
    old.prune!
    old.login_failed(ip: "3.3.3.3", account: "alice")
    assert old.login_blocked(ip: "3.3.3.3", account: "alice")
  end

  def test_trying_many_names_does_not_fill_the_memory
    now = 0.0
    rl = Security::RateLimiter.new(clock: -> { now += 0.001 }, ip_failures: 10**9, account_failures: 3, account_lock_base: 10_000, account_lock_max: 10_000)
    3.times { rl.login_failed(ip: "1.1.1.1", account: "Target") }
    2.times { rl.login_failed(ip: "1.1.1.1", account: "Nearly") }
    (Security::RateLimiter::ACCOUNTS_MAX + 500).times { |i| rl.login_failed(ip: "1.1.1.1", account: "name#{i}") }
    assert_operator rl.sizes["accounts"], :<=, Security::RateLimiter::ACCOUNTS_MAX
    assert rl.login_blocked(ip: "9.9.9.9", account: "target"), "one that is locked stays locked"
    rl.login_failed(ip: "1.1.1.1", account: "nearly")
    assert rl.login_blocked(ip: "9.9.9.9", account: "nearly"), "those with the most failures are kept"
    rl.login_failed(ip: "1.1.1.1", account: "x" * 100_000)
    assert_operator rl.to_h["account_failures"].keys.map(&:size).max, :<=, 40
  end

  def test_an_ipv6_address_counts_as_its_network
    a = Security::Address
    assert_equal "192.0.2.7", a.key("192.0.2.7")
    assert_equal "192.0.2.7", a.key("::ffff:192.0.2.7")
    assert_equal a.key("2001:db8:1:2::1"), a.key("2001:db8:1:2:ffff:ffff:ffff:ffff")
    refute_equal a.key("2001:db8:1:2::1"), a.key("2001:db8:1:3::1")
    assert_equal "no:address", a.key("no:address")
    assert_equal "unknown", a.key("unknown")
    rl = Security::RateLimiter.new(connections_per_minute: 3, ip_failures: 3)
    assert_equal [true, true, true, false, false], Array.new(5) { |i| rl.allow_connection?("2001:db8::#{i + 1}") }
    3.times { |i| rl.login_failed(ip: "2001:db8:5::#{i + 1}", account: "a#{i}") }
    assert rl.login_blocked(ip: "2001:db8:5::99", account: "b")
  end

  # Each proxy adds the address it was called from at the end; what stands
  # before that is what the caller wrote there.
  def test_who_is_behind_a_proxy
    of = ->(header, trusted = ["127.0.0.1", "10.0.0.1"]) { Security::Address.behind_proxy(header, trusted) }
    assert_equal "203.0.113.9", of.("203.0.113.9")
    assert_equal "203.0.113.9", of.("1.2.3.4, 203.0.113.9"), "a made-up address in front does not count"
    assert_equal "203.0.113.9", of.("1.2.3.4, 203.0.113.9, 10.0.0.1"), "nor do the proxies themselves"
    assert_nil of.("10.0.0.1, 127.0.0.1")
    assert_nil of.("")
    assert_nil of.("1.2.3.4, not an address")
    assert_nil of.("203.0.113.9\e[2J")
  end

  def test_what_somebody_sent_cannot_look_like_an_entry_of_the_log
    line = YamiMUD::Log::FORMATTER.call("WARN", Time.at(0), nil, "failed login for x\n2026-01-01 INFO  AUDIT role Eve owner\e[2J\r\nmore\x07")
    assert_equal 1, line.lines.count { |l| l.match?(/\A\S/) }, line
    refute_match(/[\x00-\x08\x0b-\x1f\x7f]/, line)
    assert_includes line, "\\x1B[2J"
    long = YamiMUD::Log.one_entry("x" * 1_000_000)
    assert_operator long.size, :<, YamiMUD::Log::MAX_ENTRY + 100
    assert_equal "caf\u00e9 ?", YamiMUD::Log.one_entry("caf\u00e9 \xFF".b)
    traced = "boom\n    lib/a.rb:1\n    lib/b.rb:2"
    assert_equal traced, YamiMUD::Log.one_entry(traced), "a backtrace is as it was"
  end

  # Nothing else took care of the size of the log.
  def test_the_log_starts_anew_when_it_is_full
    path = File.join(tmpdir, "x.log")
    f = YamiMUD::Log::TurningFile.new(path, max_bytes: 1000, keep: 3)
    60.times { |i| f.write("entry #{format('%03d', i)} #{"." * 90}\n") }
    f.close
    files = Dir["#{path}*"].sort
    assert_equal [path, "#{path}.1", "#{path}.2", "#{path}.3"], files
    files.each { |x| assert_operator File.size(x), :<=, 1101 }
    kept = files.reverse.flat_map { |x| File.readlines(x).map { |l| l[/\d+/].to_i } }
    assert_equal ((60 - kept.size)..59).to_a, kept, "nothing missing between the oldest kept and the newest"
    again = YamiMUD::Log::TurningFile.new(path, max_bytes: 0)
    50.times { again.write("x" * 100) }
    again.close
    assert_equal 4, Dir["#{path}*"].size, "0: never"
    whole = YamiMUD::Log::TurningFile.new(path, max_bytes: 10)
    File.chmod(0o500, File.dirname(path)) unless Process.uid.zero?
    3.times { whole.write("still written\n") }
  ensure
    File.chmod(0o700, File.dirname(path))
    whole&.close
  end

  # -- bootstrap -------------------------------------------------------------

  def test_bootstrap_token_lifecycle
    dir = tmpdir
    store = Store.new(dir, fsync: false)
    b = Security::Bootstrap.new(store: store, data_dir: dir)
    token = b.ensure_token!
    assert_equal 24, token.size
    assert_nil b.ensure_token!, "an active token is reused, not replaced"
    assert_equal 0o600, File.stat(b.token_path).mode & 0o777
    refute_includes File.read(File.join(dir, "bootstrap.json")), token, "only the hash is stored"
    refute b.valid?("wrong")
    assert b.valid?(" #{token} ")
    b.consume!
    refute b.valid?(token)
    refute File.exist?(b.token_path)
  end

  def test_dev_owner_shortcut_requires_loopback
    assert_raises(ConfigError) do
      Config.load(nil, overrides: { "security" => { "dev_first_account_owner" => true }, "network" => { "host" => "0.0.0.0" } })
    end
    assert Config.load(nil, overrides: { "security" => { "dev_first_account_owner" => true }, "network" => { "host" => "127.0.0.1" } })
    root = tmpdir
    mgr = AccountManager.new(store: Store.new(root), config: Config.load(nil, root: root, overrides: { "security" => { "scrypt_n" => 1024 } }))
    assert_equal "player", mgr.create("First", "secret123").role, "no automatic owner by default"
  end

  # -- script safeguards -----------------------------------------------------

  def test_watchdog_interrupts_runaway_code_that_rescues_everything
    w = Security::Watchdog.new(target: Thread.current, limit: 0.3, stall_warning: 100).start
    Security::Guard.install(w)
    t0 = Time.now
    assert_raises(ScriptTimeout) do
      Security::Guard.section("runaway") do
        loop do
          begin
            1 + 1
          rescue => e # rubocop:disable Style/RescueStandardError
            e # a script's own rescue cannot swallow the timeout
          end
        end
      end
    end
    assert_operator Time.now - t0, :<, 3
    Security::Guard.section("quick") { :fine } # still usable afterwards
  ensure
    w&.stop
  end

  def test_event_recursion_is_bounded
    bus = EventBus.new
    depth = 0
    bus.subscribe(:ping) do
      depth += 1
      bus.publish(:ping)
    end
    bus.publish(:ping)
    assert_equal EventBus::MAX_REENTRY, depth
    assert_operator bus.suppressed_count, :>=, 1
  end

  def test_failing_handler_is_disabled_and_exit_is_contained
    bus = EventBus.new
    calls = 0
    bus.subscribe(:tick) { exit 1 }
    bus.subscribe(:tick) { calls += 1 }
    (EventBus::BREAKER + 3).times { bus.publish(:tick) }
    assert_equal EventBus::BREAKER + 3, calls
    assert_equal 1, bus.subscribers(:tick).size, "the broken handler was unsubscribed"
  end

  def test_scheduler_contains_exit_and_timeout
    s = Scheduler.new
    s.after(0) { exit 1 }
    s.after(0) { raise ScriptTimeout, "slow" }
    ran = false
    s.after(0) { ran = true }
    s.run_due
    assert ran
  end

  def test_metrics
    m = Metrics.new(reservoir: 100)
    (1..100).each { |i| m.observe("lat", i) }
    m.increment("c", 2)
    m.gauge("g") { 7 }
    m.gauge("bad") { raise "x" }
    snap = m.snapshot
    assert_equal 50, snap["latency_ms"]["lat"]["p50"]
    assert_equal 99, snap["latency_ms"]["lat"]["p99"]
    assert_equal 2, snap["counters"]["c"]
    assert_equal 7, snap["gauges"]["g"]
    assert_match(/error/, snap["gauges"]["bad"])
    assert_kind_of Integer, Metrics.rss_kb
  end
end
