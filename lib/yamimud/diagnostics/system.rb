# frozen_string_literal: true

module YamiMUD
  # What the engine is made of at this moment and whether that is as it
  # should be (1.1.9, docs/OPERATIONS.md#diagnostics): the `engine` command
  # and the Studio's Engine page. Everything here only looks; nothing is
  # repaired, and nothing is shown of accounts, passwords or what players write.
  module Diagnostics
    class System
      EVERY = 300          # seconds between two samples of memory
      SAMPLES = 288        # a day of them
      SNAPSHOTS = 12
      DEEP_EVERY = 30      # seconds between two walks through the heap
      LARGE = 20_000       # entries of one store that are worth a look
      GROWTH = 20.0        # MB an hour that are worth a look

      attr_reader :engine, :probe, :samples, :snapshots

      def initialize(engine)
        @engine = engine
        @probe = Probe.new(engine)
        @samples = []
        @snapshots = {}
      end

      def world = @engine.world
      def network = (@network ||= Network.new(@engine))
      def now = Time.now.to_f
      def mono = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def start
        sample!
        @engine.scheduler.every(EVERY, name: "diagnostics: memory", owner: :diagnostics) { sample! }
      end

      def sample!
        gc = GC.stat
        @samples << { "at" => now.round, "rss_kb" => Metrics.rss_kb.to_i, "live" => gc[:heap_live_slots], "entities" => world&.entity_count.to_i, "sessions" => @engine.sessions.size,
                      "tasks" => @engine.scheduler.size }
        @samples.shift if @samples.size > SAMPLES
      end

      # -- memory ---------------------------------------------------------------------------------------

      def memory
        gc = GC.stat
        { "rss_mb" => mb(Metrics.rss_kb.to_i), "live_objects" => gc[:heap_live_slots], "free_slots" => gc[:heap_free_slots], "heap_pages" => gc[:heap_allocated_pages],
          "heap_use" => (100.0 * gc[:heap_live_slots] / [gc[:heap_live_slots] + gc[:heap_free_slots], 1].max).round(1), "old_objects" => gc[:old_objects],
          "allocated" => gc[:total_allocated_objects], "malloc_mb" => (gc[:malloc_increase_bytes].to_f / 1_048_576).round(1),
          "gc_runs" => gc[:count], "gc_minor" => gc[:minor_gc_count], "gc_major" => gc[:major_gc_count], "gc_ms" => gc[:time],
          "growth_mb_h" => growth, "samples" => @samples.size, "first_sample" => @samples.first }.compact
      end

      def mb(kb) = (kb / 1024.0).round(1)

      # MB an hour, from the samples of the last hours; nil before there is half
      # an hour of them (a server that has just started grows).
      def growth
        list = @samples.drop(@samples.size > 12 ? 6 : 0)
        return nil if list.size < 2 || (span = list.last["at"] - list.first["at"]) < 1800

        half = [list.size / 4, 1].max
        a = list.first(half).sum { |s| s["rss_kb"] } / half.to_f
        b = list.last(half).sum { |s| s["rss_kb"] } / half.to_f
        ((b - a) / 1024.0 / (span / 3600.0)).round(2)
      end

      # -- what there is --------------------------------------------------------------------------------

      def objects
        npcs = world.npcs
        cs = @engine.companions
        { "characters" => world.players.size, "online" => world.players.count(&:online?), "disconnected" => world.players.count { |c| !c.online? },
          "npcs" => npcs.size, "companions" => cs.enabled? ? npcs.count { |n| cs.companion?(n) } : 0, "vehicles" => of(Vehicle).size, "items" => of(Item).size,
          "entities" => world.entity_count, "areas" => world.areas.size, "rooms" => world.areas.sum { |_, a| a.rooms.size }, "prototypes" => world.areas.sum { |_, a| a.prototypes.size },
          "fights" => @engine.combat.summary["engagements"], "fighters" => @engine.combat.summary["fighters"], "projectiles" => @engine.combat.summary["projectiles"],
          "sessions" => @engine.sessions.size, "session_states" => @engine.sessions.values.group_by { |s| s.state_name.to_s }.transform_values(&:size),
          "definitions" => definitions, "packs" => @engine.loader.loaded.size }
      end

      def of(kind) = [].tap { |l| world.each_entity { |e| l << e if e.is_a?(kind) } }
      def definitions = @engine.content.kinds.sum { |k| @engine.content.all(k).size }

      # How much each part of the engine keeps in its lists, the longest first:
      # [["rpg.@sent_skills", 120], ...]. Counted, not walked through.
      def stores(limit = nil)
        parts = { "world" => world, "scheduler" => @engine.scheduler, "events" => @engine.events, "sessions" => @engine.sessions, "environment" => @engine.environment,
                  "interactions" => @engine.interactions, "dynamics" => @engine.dynamics, "limits" => @engine.instance_variable_get(:@rate_limiter), "jobs" => @engine.jobs }
        Engine::Housekeeping::SYSTEMS.each { |n| parts[n.to_s] = @engine.instance_variable_get(:"@#{n}") }
        out = parts.compact.flat_map do |name, part|
          next [[name, part.size]] if part.is_a?(Hash)

          part.instance_variables.filter_map do |iv|
            v = part.instance_variable_get(iv)
            ["#{name}.#{iv.to_s.delete('@')}", v.size] if v.is_a?(Hash) || v.is_a?(Array) || v.is_a?(Set)
          end
        end
        out = out.sort_by { |_, n| -n }
        limit ? out.first(limit) : out
      end

      # Walks the whole heap: what is still held of what is gone. Takes some
      # tenths of a second in a large world; nobody is served meanwhile.
      def retained
        started = mono
        GC.start
        out = { "characters" => 0, "entities" => 0, "sessions" => 0, "connections" => 0 }
        kinds = Hash.new(0)
        ObjectSpace.each_object(Entity) do |e|
          next if e.is_a?(Room) || e.world
          next if e.is_a?(Character) && (s = e.session) && !(s.respond_to?(:closed?) && s.closed?)

          e.is_a?(Character) ? out["characters"] += 1 : out["entities"] += 1
          kinds[e.class.name.split("::").last] += 1
        end
        ObjectSpace.each_object(Session) { |s| out["sessions"] += 1 if s.closed? }
        ObjectSpace.each_object(Connection) { |c| out["connections"] += 1 if c.closed? }
        out.merge("kinds" => kinds, "ms" => ((mono - started) * 1000).round(1))
      end

      # Only when it is asked for, and not again at once.
      def deep!(by = nil)
        left = @deep_at ? @deep_at + DEEP_EVERY - mono : 0
        raise ValidationError, "That looks at every object there is and takes a moment. It can be done again in #{left.ceil} seconds." if left.positive?

        @deep_at = mono
        Log.audit("DIAGNOSTICS deep inspection#{" by #{by}" if by}")
        r = retained
        @deep_at = mono
        r
      end

      # -- timers ---------------------------------------------------------------------------------------

      def timers
        tasks = @engine.scheduler.tasks
        groups = tasks.group_by { |t| t.label.to_s.sub(/[#@:].*\z/, "").sub(/ (?:[\w\-]*\d[\w\-]*|room|area|zone)\b.*\z/, "").strip[0, 40] }
        { "tasks" => tasks.size, "repeating" => tasks.count(&:repeating?), "due_in" => @engine.scheduler.next_due_in&.round(2), "lasting" => @engine.logic.timers.size,
          "groups" => groups.map { |n, l| { "name" => n, "tasks" => l.size, "repeating" => l.count(&:repeating?), "next" => l.map { |t| t.at - @engine.scheduler.now }.min.round(1) } }.sort_by { |g| -g["tasks"] },
          "orphans" => orphans(tasks).map(&:label) }
      end

      # Tasks of somebody or something that is no longer there.
      def orphans(tasks = @engine.scheduler.tasks)
        tasks.select do |t|
          o = t.owner
          (o.is_a?(Entity) && !o.is_a?(Room) && o.world.nil?) || ((o.is_a?(Session) || o.is_a?(Connection)) && o.closed?)
        end
      end

      # -- events ---------------------------------------------------------------------------------------

      def events
        all = @engine.events.all
        owners = all.values.flatten.group_by { |s| @probe.owner_name(s.owner) }.transform_values(&:size)
        { "events" => all.size, "handlers" => all.sum { |_, l| l.size }, "owners" => owners.sort_by { |_, n| -n }.to_h, "errors" => @engine.events.error_count, "stopped" => @engine.events.suppressed_count,
          "disabled" => disabled, "obsolete" => obsolete.map { |s| "#{s.event} (#{@probe.owner_name(s.owner)})" }, "probe" => @probe.state }
      end

      def disabled = @engine.events.disabled.map { |d| { "event" => d[:event].to_s, "owner" => @probe.owner_name(d[:owner]), "at" => d[:at], "error" => d[:error] } }

      def handlers(event)
        @engine.events.subscribers(event).map do |s|
          c = @probe.counts[s]
          { "priority" => s.priority, "owner" => @probe.owner_name(s.owner), "failures" => s.failures, "from" => s.callable.source_location&.then { |f, n| "#{f.sub("#{ROOT}/", '')}:#{n}" } }
            .merge(c ? @probe.count_h(c) : {}).compact
        end
      end

      # Handlers of a pack that is not loaded, or of somebody who is gone.
      def obsolete
        packs = @engine.loader.loaded.keys.map(&:to_s)
        @engine.events.all.values.flatten.select do |s|
          o = s.owner
          next true if (o.is_a?(Session) || o.is_a?(Connection)) && o.closed?
          next true if o.is_a?(Entity) && !o.is_a?(Room) && o.world.nil?

          (m = o.to_s.match(/\Apack:(.+)\z/)) && !packs.include?(m[1])
        end
      end

      # -- storage --------------------------------------------------------------------------------------

      def storage
        st = @engine.durability_status
        { "waiting_jobs" => @engine.writer&.queue_depth.to_i, "journal_bytes" => @engine.store.journal.size, "degraded" => @engine.store.degraded?, "fallback" => @engine.store.fallback_active?,
          "changed_characters" => world.dirty_characters.size, "changed_areas" => world.dirty_states.size, "waiting_documents" => world.pending_writes.keys.map(&:to_s).first(50),
          "records_kept" => world.audit_stats, "held_bytes" => st["held_bytes"], "held_connections" => st["held_connections"], "failures" => st["failures"],
          "commit_ms" => @engine.metrics_snapshot["latency_ms"]["storage.commit_ms"], "last_error" => @engine.store.last_error&.message }.compact
      end

      # -- all of it ------------------------------------------------------------------------------------

      # [[name, "good" | "watch" | "bad", text]]: what an operator looks at first. Cheap.
      def health
        m = @engine.metrics_snapshot(window: 300)
        g = m["gauges"]
        loop_ms = m["latency_ms"]["loop.work_ms"] || {}
        out = []
        add = ->(name, state, text) { out << [name, state, text] }
        p95 = loop_ms["p95"].to_f
        add.("game loop", p95 > 250 ? "bad" : (p95 > 50 ? "watch" : "good"), "95 of 100 rounds within #{p95.round(1)} ms, at most #{loop_ms['max'].to_f.round(1)} ms (5 minutes)")
        gr = growth
        add.("memory", gr && gr > GROWTH ? "watch" : "good", "#{mb(Metrics.rss_kb.to_i)} MB#{", #{format('%+.1f', gr)} MB an hour" if gr}")
        st = storage
        add.("storage", st["degraded"] ? "bad" : (st["waiting_jobs"] > 50 ? "watch" : "good"), st["degraded"] ? "saving fails: #{st['last_error']}" : "#{st['waiting_jobs']} job(s) wait, #{st['changed_characters']} character(s) and #{st['changed_areas']} area(s) to save")
        held = st["held_bytes"].to_i
        add.("network", held > 1_000_000 ? "watch" : "good", "#{g['connections']} connection(s), #{held} bytes held back")
        ev = @engine.events
        add.("events", ev.disabled.empty? ? "good" : "watch", "#{ev.all.sum { |_, l| l.size }} handlers, #{ev.disabled.size} switched off after failures, #{ev.error_count} error(s) since the start")
        l = @engine.logic
        add.("triggers and timers", l.defs.problems.empty? && l.state["off"].empty? ? "good" : "watch", "#{l.defs.all('trigger').size} trigger(s), #{l.timers.size} timer(s) running, #{l.state['off'].size} switched off, #{l.defs.problems.size} problem(s)")
        o = orphans.size
        add.("tasks", o.zero? ? "good" : "watch", "#{@engine.scheduler.size} waiting#{", #{o} of something that is gone" if o.positive?}")
        out
      end

      # What may be wrong: [[severity, text]]. deep: also walks the heap (#deep!).
      def findings(deep: false, by: nil)
        out = []
        health.each { |name, state, text| out << [state == "bad" ? "error" : "warning", "#{name}: #{text}"] unless state == "good" }
        orphans.first(20).each { |t| out << ["warning", "a task of something that is gone: #{t.label}"] }
        @engine.logic.timers.orphans.each { |n| out << ["warning", "a lasting timer without an owner: #{n} ('timer clean')"] }
        obsolete.first(20).each { |s| out << ["warning", "a handler of #{@probe.owner_name(s.owner)}, which is not there, hears #{s.event}"] }
        @engine.events.disabled.each { |d| out << ["warning", "the handler of #{@probe.owner_name(d[:owner])} for #{d[:event]} was switched off after failures: #{d[:error]}"] }
        @engine.logic.defs.problems.first(20).each { |p| out << ["warning", "definition: #{p}"] }
        references.each { |t| out << ["warning", t] }
        stores.each { |name, n| out << ["note", "#{name} holds #{n} entries"] if n > LARGE }
        fights.each { |t| out << ["warning", t] }
        world.integrity_report.first(20).each { |p| out << ["error", "world: #{p}"] }
        if deep
          r = deep!(by)
          { "characters" => "character(s) who are not in the game", "sessions" => "closed session(s)", "connections" => "closed connection(s)" }.each do |k, words|
            out << [r[k] > 25 ? "warning" : "note", "#{r[k]} #{words} still in memory"] if r[k] > 5
          end
          out << ["note", "#{r['entities']} thing(s) that are not in the world still in memory (drafts and things that are made ready count too)"] if r["entities"] > 500
        end
        out
      end

      # Content that names what is not there.
      def references
        out = []
        missing = world.npcs.flat_map(&:behaviors).uniq.reject { |b| @engine.content.get(:behavior, b) }
        out << "NPCs use behaviors that no pack defines: #{missing.first(10).join(', ')}" unless missing.empty?
        gone = world.npcs.filter_map(&:proto_id).uniq.reject { |id| world.prototype(id) }
        out << "NPCs of prototypes that are gone: #{gone.first(10).join(', ')}" unless gone.empty?
        gone = of(Item).filter_map(&:proto_id).uniq.reject { |id| world.prototype(id) }
        out << "items of prototypes that are gone: #{gone.first(10).join(', ')}" unless gone.empty?
        out
      end

      # Fights in which nobody is.
      def fights
        n = @engine.combat.summary["engagements"].to_i
        fighters = @engine.combat.summary["fighters"].to_i
        n > fighters + 5 ? ["#{n} fights are open for #{fighters} fighters"] : []
      end

      # -- snapshots ------------------------------------------------------------------------------------

      # Everything that can be counted, kept in memory to be compared later.
      def snapshot!(name = nil)
        name = (name || Time.now.strftime("%H:%M:%S")).to_s[0, 30]
        @snapshots.delete(name)
        @snapshots[name] = count
        @snapshots.shift if @snapshots.size > SNAPSHOTS
        name
      end

      def count
        m = memory
        o = objects
        h = { "rss_mb" => m["rss_mb"], "live_objects" => m["live_objects"], "gc_runs" => m["gc_runs"] }
        o.each { |k, v| h[k] = v if v.is_a?(Numeric) }
        h["tasks"] = @engine.scheduler.size
        h["lasting_timers"] = @engine.logic.timers.size
        h["handlers"] = @engine.events.all.sum { |_, l| l.size }
        h["event_errors"] = @engine.events.error_count
        h["waiting_jobs"] = @engine.writer&.queue_depth.to_i
        { "at" => now.round, "numbers" => h, "stores" => stores.to_h }
      end

      # What is different: {"from", "to", "seconds", "rows" => [[name, was, is, difference]]}, the
      # largest differences first. to: nil for now.
      def compare(from, to = nil)
        raise ValidationError, "There is no snapshot yet ('engine snapshot')." if @snapshots.empty?

        from ||= @snapshots.keys.last
        a = @snapshots[from.to_s] or raise ValidationError, "There is no snapshot #{from} (#{@snapshots.keys.join(', ')})."
        b = to ? @snapshots[to.to_s] || raise(ValidationError, "There is no snapshot #{to} (#{@snapshots.keys.join(', ')}).") : count
        rows = %w[numbers stores].flat_map do |part|
          (a[part].keys | b[part].keys).filter_map do |k|
            x = a[part][k] || 0
            y = b[part][k] || 0
            [k, x, y, (y - x).round(1)] unless x == y
          end.sort_by { |r| -r[3].abs }
        end
        { "from" => from.to_s, "to" => to || "now", "seconds" => b["at"] - a["at"], "rows" => rows }
      end
    end
  end
end
