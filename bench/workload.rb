# frozen_string_literal: true

# A long evening in a real server (1.1.9): the ready-made configuration with
# every pack and the demonstration of triggers, and players over real
# connections who come, play, leave, lose their connection and come back,
# while staff spawn and destroy, and reload packs, whole and in part.
#
#   ruby bench/workload.rb [--players 24] [--minutes 30] [--selector epoll|select] [--hotboot] [--out FILE]
#
# The players fight, walk, swim, board vessels, trade, eat, talk, use the
# Demonstration Hall, and type what is no command. What it measures each
# minute: memory, the game loop, how long an answer takes. At the end everybody
# leaves; then it asks 'engine compare' and 'engine diagnostics deep' what is
# still there, and reads the server's log for errors. Exit code 1 if anything
# is wrong. test/integration/test_workload.rb runs half a minute of it.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "yaml"
require "json"
require "tmpdir"
require "fileutils"
require "net/http"
require "rbconfig"
require "socket"
require "yamimud"

opts = { players: 24, minutes: 30.0, selector: nil, out: nil, seed: 5, staff_every: 6.0 }
OptionParser.new do |o|
  o.on("--players N", Integer) { |v| opts[:players] = v }
  o.on("--minutes N", Float) { |v| opts[:minutes] = v }
  o.on("--selector NAME", "epoll or select") { |v| opts[:selector] = v }
  o.on("--hotboot", "a hot reboot in the middle") { opts[:hotboot] = true }
  o.on("--staff-every S", Float) { |v| opts[:staff_every] = v }
  o.on("--seed N", Integer) { |v| opts[:seed] = v }
  o.on("--out FILE", "results as JSON") { |v| opts[:out] = v }
end.parse!

# A Telnet client that is patient and forgets what it has read.
class Visitor
  class Gone < StandardError; end

  def initialize(port)
    @s = TCPSocket.new("127.0.0.1", port)
    @s.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
    @buf = +"".b
  end

  def line(text) = @s.write("#{text}\r\n")

  def read(seconds)
    return nil unless @s.wait_readable(seconds)

    data = @s.read_nonblock(65_536, exception: false)
    raise Gone if data.nil?

    data = +"" if data == :wait_readable
    (@buf << data).tap { |b| b.replace(b.byteslice(-20_000, 20_000)) if b.bytesize > 40_000 }
    data
  end

  # Waits until the text has come, and drops everything up to it.
  def expect(what, seconds = 60)
    ends = now + seconds
    loop do
      if (i = what.is_a?(Regexp) ? (@buf =~ what) : @buf.index(what.b))
        return @buf.slice!(0, i + (what.is_a?(Regexp) ? $~[0].bytesize : what.bytesize)) # rubocop:disable Style/SpecialGlobalVars
      end
      left = ends - now
      raise Gone, "no #{what.inspect} within #{seconds} s: #{@buf.byteslice(-300, 300)}" if left <= 0

      read([left, 1].min)
    end
  end

  def settle(seconds)
    ends = now + seconds
    while (left = ends - now).positive?
      read(left)
    end
    text = @buf.dup
    @buf.clear
    text.force_encoding("UTF-8").scrub.gsub(/\e\[[0-9;]*[A-Za-z]/, "")
  end

  # The server says goodbye and closes.
  def quit!
    line("quit")
    settle(5)
  rescue Gone, SystemCallError
    nil
  ensure
    cut!
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  def cut! = @s.close
end

root = Dir.mktmpdir("yamimud-workload")
FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)

# A pack of its own: brings players to where things happen, and is different
# each time it is reloaded.
pack_file = File.join(root, "content", "workload", "pack.rb")
FileUtils.mkdir_p(File.dirname(pack_file))
write_pack = lambda do |n|
  File.write(pack_file, <<~RUBY)
    command("wlgo", hidden: true, help: "Workload: goes to a room. Not for players. Made by bench/workload.rb. It is never in a game.") do |ctx|
      room = ctx.world.room(ctx.arg(0)) or ctx.fail!("Nowhere.")
      ctx.world.move_actor(ctx.actor, room, silent: true)
      ctx.reply("WLGO")
    end
    rule :wl_busy, when: { compare: ["room.players", ">=", #{1 + (n % 3)}] }
    trigger :wl_enter, on: :enter, attach: "area:arena", when: { rule: "wl_busy" }, cooldown: 3, do: [{ set: { wl_seen: "+1" } }, { tell: "Version #{n} sees you." }]
    trigger :wl_fight, on: :fight, attach: "world", who: "anyone", do: [{ set: { wl_fights: "+1" } }]
    trigger :wl_death, on: :death, attach: "npc:arena:wolf", who: "anyone", do: [{ echo: "The pack howls.", kind: "environment" }]
    trigger(:wl_say, on: :say, attach: "world", chance: 20) { |run, api| api.emote(run.actor, "nods.") if run.actor && api.rule?("wl_busy", run.actor) }
    #{"trigger :wl_extra, on: :leave, attach: \"area:arena\", do: [{ tell: \"Come back.\" }]" if n.odd?}
    timer :wl_tick, every: "#{2 + (n % 2)}s", do: [{ condition: "wl_wind", scope: "area:arena", value: #{n % 7}, seconds: 5 }]
    timer :wl_fuse, after: "3s", owner: :entity, start: :manual, do: [{ destroy: "subject" }]
    trigger :wl_spawned, on: :spawn, attach: "item:arena:javelin", who: "anyone", do: [{ timer: "wl_fuse", for: "subject" }]
    on(:actor_entered) { |e| e[:actor][:wl_last] = #{n} if e[:actor].is_a?(YamiMUD::Character) }
  RUBY
end
write_pack.call(1)

free_port = -> { TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } } }
port = free_port.call
mport = free_port.call
config = YAML.load_file(File.join(YamiMUD::ROOT, "config", "yamimud.yml"))
%w[storage logging security studio tls deployment].each { |k| config.delete(k) }
config["network"] = { "host" => "127.0.0.1", "port" => port, "max_connections" => opts[:players] * 3, "max_per_host" => opts[:players] * 3, "linkdead_timeout" => 5, "commands_per_second" => 50, "command_burst" => 100,
                      "selector" => opts[:selector] }.compact
config["tls"] = { "enabled" => false }
config["websocket"] = { "enabled" => false }
config["studio"] = { "enabled" => false }
config["deployment"] = { "enabled" => false }
config["security"] = { "connections_per_minute" => 100_000, "ip_failure_limit" => 100_000, "scrypt_n" => 1024, "dev_first_account_owner" => true, "hash_workers" => 1 }
config["game"]["content_packs"] += %w[logic_demo workload]
config["metrics"] = { "http" => { "enabled" => true, "port" => mport } }
config["logging"] = { "file" => "log/server.log", "stdout" => false }
cfg = File.join(root, "yamimud.yml")
File.write(cfg, YAML.dump(config))
out = File.join(root, "stdout.log")
pid = Process.spawn(RbConfig.ruby, File.expand_path("../bin/yamimud", __dir__), "--config", cfg, "--root", root, out: out, err: out)
at_exit do
  Process.kill("TERM", pid) rescue nil # rubocop:disable Style/RescueModifier
  Process.wait(pid) rescue nil # rubocop:disable Style/RescueModifier
  FileUtils.rm_rf(root)
end
deadline = Time.now + 120
begin
  TCPSocket.new("127.0.0.1", port).close
rescue Errno::ECONNREFUSED
  abort "the server did not start: #{File.read(out)[-2000..]}" if Time.now > deadline
  sleep 0.2
  retry
end

rss = -> { File.foreach("/proc/#{pid}/status").find { |l| l.start_with?("VmRSS:") }.split[1].to_i / 1024.0 }
metrics = ->(window) { JSON.parse(Net::HTTP.get(URI("http://127.0.0.1:#{mport}/metrics.json?window=#{window.ceil}"))) }
clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

letters = ->(i) { (97 + (i / 26)).chr + (97 + (i % 26)).chr }
enter = lambda do |account, name, fresh|
  v = Visitor.new(port)
  v.expect("Account name:")
  v.line(account)
  if fresh
    v.expect("(y/n)")
    v.line("y")
    v.expect("Choose")
    v.line("secret12345")
    v.expect("Repeat")
    v.line("secret12345")
    v.expect("Choice:")
    v.line("new")
    v.expect("Character name:")
    v.line(name)
  else
    v.expect("Password:")
    v.line("secret12345")
    v.expect("Choice:")
    v.line(name)
  end
  v.expect(/Exits|Welcome/)
  v
end

FIGHT = ["attack wolf", "attack sparrer", "attack dummy", "attack archer", "flee", "stand", "consider wolf", "combat", "affects", "get all", "north", "south", "east", "west"].freeze
SEA = ["swim north", "swim south", "dive", "surface", "environment", "board sailboat", "board submarine", "disembark", "north", "south", "map", "look"].freeze
HALL = ["pull lever", "turn wheel", "turn valve", "get token", "quest accept round", "quest complete round", "north", "south", "east", "west", "up", "down", "ladder", "look attendant", "drop token"].freeze
TOWN = ["menu stew", "eat stew", "list", "buy bread", "inventory", "equipment", "score", "skills", "travel the harbor", "stop", "map text", "north", "south", "east", "west", "help combat", "notes", "achievements", "sit", "stand",
        "who", "messages hide movement", "messages show all", "nonsense words", "emote waves", "gossip hello", "{red}x{x}", "tell nobody hi", "a" * 300].freeze
PLACES = [["arena:yard", FIGHT], ["saltmere:basin", SEA], ["demohall:hall", HALL], ["showcase:cafeteria", TOWN], ["arena:ring", FIGHT], ["demohall:machines", HALL], ["market:square", TOWN], ["skyfield:hangar", TOWN]].freeze

count = Hash.new(0)
lock = Mutex.new
tally = ->(what, n = 1) { lock.synchronize { count[what] += n } }
trips = Queue.new
broken = Queue.new
running = true
paused = false

boss = enter.call("Workstaff", "Wilhelm", true)
staff = lambda do |line, wait = 0.3|
  boss.line(line)
  boss.settle(wait)
end

bots = (0...opts[:players]).map do |i|
  Thread.new do
    rng = Random.new(opts[:seed] + i)
    account = "Visitor#{letters.(i)}"
    name = "Guest#{letters.(i)}"
    fresh = true
    while running
      begin
        v = enter.call(account, name, fresh)
        fresh = false
        tally.(:logins)
        place, lines = PLACES[(i + count[:logins]) % PLACES.size]
        v.line("wlgo #{place}")
        rng.rand(8..25).times do |k|
          break unless running
          sleep 0.1 while paused

          v.line(lines[rng.rand(lines.size)])
          tally.(:commands)
          if (k % 4).zero?
            nonce = rng.rand(1_000_000).to_s
            t = clock.call
            v.line("say #{nonce}")
            v.expect(nonce, 30)
            trips << (clock.call - t)
            tally.(:commands)
          end
          v.settle(0.2 + (rng.rand * 0.5))
        end
        case rng.rand(3)
        when 0 then v.quit!
        when 1 then v.cut!
        else # (comes back before the server has given up on them)
          v.cut!
          v = enter.call(account, name, false)
          tally.(:returns)
          v.settle(0.5)
          v.quit!
        end
      rescue Visitor::Gone, SystemCallError, IOError => e
        tally.(:cut_off)
        broken << "#{name}: #{e.class.name.split('::').last} #{e.message[0, 200]}" if running && !paused
        sleep 1
      end
    end
  end
end

results = { "version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "players" => opts[:players], "minutes" => opts[:minutes], "minute" => [] }
started = clock.call
ends = started + (opts[:minutes] * 60)
step = [60.0, opts[:minutes] * 60 / 4].min
report_at = started + step
rounds = 0
rebooted = !opts[:hotboot]
problems = []
staff.call("wlgo arena:yard")
puts "YamiMUD #{YamiMUD::VERSION}, Ruby #{RUBY_VERSION}: #{opts[:players]} players for #{opts[:minutes]} minutes (#{opts[:selector] || 'the default reactor'})"
puts format("%7s %8s %8s %9s %9s %9s %9s %9s %8s", "minute", "commands", "logins", "answer 50", "answer 95", "answer 99", "loop 99", "loop max", "rss MB")
while clock.call < ends
  rounds += 1
  %w[wolf wolf sparrer dummy].each { |n| staff.call("spawn arena:#{n}", 0.05) }
  3.times { staff.call("spawn arena:javelin", 0.05) }
  staff.call("drop all", 0.1)
  staff.call("reset run", 0.1)
  staff.call("purge all", 0.2) if (rounds % 4).zero?
  tally.(:spawned, 7)
  write_pack.call(rounds + 1)
  said = case rounds % 5
         when 0 then staff.call("reload workload", 1.0)
         when 1 then staff.call("reload workload triggers timers conditions", 1.0)
         when 2 then staff.call("reload workload commands events", 1.0)
         when 3 then staff.call("reload logic_demo", 1.0)
         else staff.call("reload combat presentation abilities", 1.5)
         end
  tally.(:reloads)
  problems << "a reload said: #{said.strip[0, 400]}" if said.match?(/failed|cannot be|incident/i)
  if rounds == 2
    staff.call("engine snapshot start", 0.5)
  end
  if !rebooted && clock.call > started + (opts[:minutes] * 30)
    rebooted = true
    paused = true
    boss.line("copyover")
    boss.expect("Hot reboot complete", 120)
    paused = false
    tally.(:hotboots)
  end
  if clock.call >= report_at
    report_at += step
    list = Array.new(trips.size) { trips.pop }.sort
    at = ->(p) { list.empty? ? 0.0 : (list[[(list.size * p).to_i, list.size - 1].min] * 1000).round(1) }
    m = metrics.call(step)
    l = m.dig("latency_ms", "loop.work_ms") || {}
    row = { "minute" => ((clock.call - started) / 60).round(1), "commands" => count[:commands], "logins" => count[:logins], "answer_ms" => { "p50" => at.(0.5), "p95" => at.(0.95), "p99" => at.(0.99) },
            "loop_ms" => { "p50" => l["p50"], "p99" => l["p99"], "max" => l["max"] }, "rss_mb" => rss.call.round(1) }
    results["minute"] << row
    puts format("%7.1f %8d %8d %9.1f %9.1f %9.1f %9.1f %9.1f %8.1f", row["minute"], row["commands"], row["logins"], *row["answer_ms"].values, l["p99"].to_f, l["max"].to_f, row["rss_mb"])
    $stdout.flush
  end
  left = opts[:staff_every] - 3
  boss.settle([left, 0.1].max)
end

# -- everybody goes home ------------------------------------------------------
running = false
bots.each { |t| t.join(60) }
staff.call("purge all", 0.5)
staff.call("wlgo sanctum:garden", 0.3)
gone = clock.call + 60
sleep 0.5 until metrics.call(60).dig("gauges", "connections").to_i <= 1 || clock.call > gone
# (a fight is remembered for five minutes, in case it goes on; what was of use
# for a moment goes with the next round of tidying)
boss.settle(opts[:minutes] < 5 ? (opts[:minutes] * 15) + 5 : 435)
deep = staff.call("engine diagnostics deep", 8.0)
compare = staff.call("engine compare start", 3.0)
health = staff.call("engine health", 1.0)
log = Dir[File.join(root, "log", "*.log")].sum(+"") { |f| File.read(f, encoding: "utf-8").scrub }
errors = log.scan(/^.*(?:ERROR|FATAL).*$/).map { |x| x[0, 300] }
problems.concat(errors.first(20).map { |e| "log: #{e}" })
problems.concat(Array.new(broken.size) { broken.pop }.first(20))
problems << "the server has ended" if Process.wait(pid, Process::WNOHANG)
problems.concat(deep.lines.grep(/^\s*(?:error|warning)/).map { |x| "diagnostics: #{x.strip[0, 300]}" }.grep_v(/game loop|memory:/))
results.merge!("counts" => count.transform_keys(&:to_s), "diagnostics" => deep.lines.map(&:rstrip).grep(/error|warning|note|Nothing/), "compare" => compare.lines.map(&:rstrip).reject(&:empty?).first(60),
               "health" => health.lines.map(&:strip).grep(/good|watch|bad/), "problems" => problems)
puts "", "altogether: #{count.map { |k, v| "#{v} #{k.to_s.tr('_', ' ')}" }.join(', ')}", "", "what the engine finds when everybody has left:", *results["diagnostics"].map { |x| "  #{x.strip}" }
puts "what is different from the beginning:", *results["compare"].first(30).map { |x| "  #{x}" }, *results["health"].map { |x| "  #{x}" }
File.write(opts[:out], JSON.pretty_generate(results)) if opts[:out]
puts "", problems.empty? ? "no problems" : "PROBLEMS:\n  #{problems.join("\n  ")}"
exit(problems.empty? ? 0 : 1)
