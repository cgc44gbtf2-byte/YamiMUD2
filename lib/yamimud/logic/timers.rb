# frozen_string_literal: true

module YamiMUD
  module Logic
    # Timers that are kept: across a restart, a hot reboot, a crash and a
    # reload of their pack. What is saved is the name of a definition and some
    # numbers, never code. The Scheduler does the waiting, as for everything
    # else; the timers of combat, effects and packs (api.after, every) are not
    # touched by this and are not kept, as before.
    #
    # A timer has one name, and so there is never a second one: "closing_time"
    # (of the world, an area or a zone), or "fuse@i-3f2a" for one that an
    # action started for a thing or somebody.
    class Timers
      MAX_FOR_ONE = 20
      FAILURES = 5
      CATCH_UP = 10
      SPREAD = 0.1 # seconds between missed runs that are made up for

      def initialize(system)
        @system = system
        @list = {}   # name => {"def", "owner", "made", "next", "every", "runs", "left", "over", ...}
        @tasks = {}  # name => the scheduler's task
        @failed = Hash.new(0)
      end

      def engine = @system.engine
      def world = engine.world
      def defs = @system.defs
      def now = @system.now
      def size = @tasks.size
      def any? = !@list.empty?
      def [](name) = @list[name.to_s]
      def names = @list.keys

      def definition!(id, near: nil) = defs.get("timer", id, near: near) || raise(ValidationError, "There is no timer #{id}.")

      # -- coming back ----------------------------------------------------------------------------------

      # What was saved, and when. How the time in between counts is each
      # timer's own matter (downtime).
      def load!(saved, at)
        @list = saved.select { |_, t| t.is_a?(Hash) && t["def"].is_a?(String) }
        @down_since = at.positive? ? at : nil
      end

      def to_h = @list

      # Definitions in force and timers that run are brought together: one that
      # is new begins, one whose definition is gone ends, one whose interval
      # has changed goes by the new one. Nothing starts twice.
      def reconcile!
        back = @down_since
        @down_since = nil
        t = now
        @list.delete_if do |name, x|
          d = defs.get("timer", x["def"])
          gone = d.nil? || (d["owner"] == "entity") != x["owner"].to_s.start_with?("e:")
          stop_task(name) if gone
          gone
        end
        @list.each do |name, x|
          d = defs.get("timer", x["def"])
          every = d["every"] && Schema.span(d["every"])
          if x["every"] != every
            x["every"] = every
            x["next"] = [x["next"].to_f, t + every].min if every && !x["over"]
          end
          come_back(name, x, d, back, t) if back && !x["left"] && !x["over"]
        end
        defs.each("timer") do |d|
          next if d["owner"] == "entity" || d["start"] == "manual" || !d.on? || @list.key?(d.key)

          begin!(d, d.key, home(d))
        end
        @list.each_key { |name| schedule(name) }
      end

      # The server was down from `from` to `t`.
      def come_back(name, x, d, from, t)
        down = [t - from, 0.0].max
        case d["downtime"] || "pause"
        when "pause" then x["next"] = [x["next"].to_f, from].max + down
        when "resume" then x["next"] = t if x["next"].to_f < t
        when "skip"
          return if x["next"].to_f >= t

          x["every"] ? x["next"] += x["every"] * ((t - x["next"]) / x["every"]).ceil : over!(name, x)
          @system.stats[:timers_skipped] += 1
        when "catch_up"
          return if x["next"].to_f >= t

          missed = x["every"] ? ((t - x["next"]) / x["every"]).floor + 1 : 1
          x["owe"] = [missed, (d["catch_up"] || CATCH_UP).to_i].min - 1
          x["then"] = x["next"] + (x["every"] * missed) if x["every"]
          x["next"] = t
        end
      end

      def home(d)
        return "area:#{d.area}" if d.area && d["owner"] != "world"
        return d.origin if d.origin.start_with?("zone:")

        "world"
      end

      # -- starting and stopping ------------------------------------------------------------------------

      def begin!(d, name, owner, seconds: nil)
        t = now
        every = d["every"] && Schema.span(d["every"])
        first = if seconds then t + Schema.span(seconds, "seconds")
                elsif d["at"] then Schema.moment(d["at"])
                else t + (d["after"] ? Schema.span(d["after"]) : every)
                end
        x = @list[name] = { "def" => d.key, "owner" => owner, "made" => t.round(1), "next" => first.round(2), "every" => every, "runs" => 0 }.compact
        if d["at"] && first < t
          (d["downtime"] || "skip") == "skip" ? over!(name, x) : x["next"] = t
        end
        schedule(name)
        @system.save!
        x
      end

      # What an action, a command or a script asks for.
      def command(id, what, owner: nil, near: nil, seconds: nil, actor: nil)
        d = definition!(id, near: near)
        raise ValidationError, "#{d.key} is a timer for each thing or person: say for whom." if d["owner"] == "entity" && owner.nil?

        owner = nil unless d["owner"] == "entity"
        name = owner ? "#{d.key}@#{owner.id}" : d.key
        case what
        when "start" then return @list[name] if @list[name] && !@list[name]["over"] && !@list[name]["left"]

          @list[name] && @list[name]["left"] ? resume!(name) : start!(d, name, owner, seconds)
        when "restart"
          stop!(name) if @list[name]
          start!(d, name, owner, seconds)
        when "stop" then @list[name] && stop!(name)
        when "suspend" then suspend!(name)
        when "resume" then resume!(name)
        else raise ValidationError, "timer: do is start, restart, stop, suspend or resume"
        end
        @list[name]
      end

      def start!(d, name, owner, seconds)
        raise ValidationError, "#{d.key} is switched off." unless d.on?

        if owner
          raise ValidationError, "#{owner.name} has too many timers." if @list.count { |_, x| x["owner"] == "e:#{owner.id}" } >= MAX_FOR_ONE
        end
        raise ValidationError, "There are too many timers (logic.max_timers)." if @list.size >= @system.limit("max_timers", 10_000).to_i

        x = begin!(d, name, owner ? "e:#{owner.id}" : home(d), seconds: seconds)
        x["who"] = owner.name if owner.is_a?(Character)
        x
      end

      def stop!(name)
        x = @list[name.to_s] or raise ValidationError, "There is no timer #{name} running."
        stop_task(name.to_s)
        d = defs.get("timer", x["def"])
        # (one that starts by itself would be back with the next reload: it is over, not gone)
        d && d["owner"] != "entity" && d["start"] != "manual" ? over!(name.to_s, x) : @list.delete(name.to_s)
        @failed.delete(name.to_s)
        @system.save!
        true
      end

      def suspend!(name)
        x = @list[name.to_s] or raise ValidationError, "There is no timer #{name} running."
        raise ValidationError, "#{name} is over." if x["over"]
        return x if x["left"]

        x["left"] = [x["next"].to_f - now, 0.0].max.round(2)
        stop_task(name.to_s)
        @system.save!
        x
      end

      def resume!(name)
        x = @list[name.to_s] or raise ValidationError, "There is no timer #{name}."
        raise ValidationError, "#{name} is not suspended." unless x["left"]

        x["next"] = (now + x.delete("left").to_f).round(2)
        x.delete("away")
        @failed.delete(name.to_s)
        schedule(name.to_s)
        @system.save!
        x
      end

      def over!(name, x)
        stop_task(name)
        x["over"] = true
        x.delete("owe")
        x.delete("then")
        x
      end

      def stop_task(name) = @tasks.delete(name)&.cancel!

      def schedule(name)
        x = @list[name] or return
        stop_task(name)
        d = defs.get("timer", x["def"])
        return if x["over"] || x["left"] || d.nil? || !d.on?

        # (somebody who is not in the game: it waits for them)
        return if x["owner"].to_s.start_with?("e:") && owner_of(x).nil? && (x["who"] ? away!(name, x) : (@list.delete(name) || true))

        @tasks[name] = engine.scheduler.after([x["next"].to_f - now, 0.0].max, name: "timer #{name}") { fire(name) }
      end

      def owner_of(x)
        o = x["owner"].to_s
        o.start_with?("e:") ? world.find(o.delete_prefix("e:")) : nil
      end

      # -- running --------------------------------------------------------------------------------------

      def fire(name)
        @tasks.delete(name)
        x = @list[name] or return
        d = defs.get("timer", x["def"]) or return @list.delete(name)
        subject = owner_of(x)
        return gone_owner(name, x) if x["owner"].to_s.start_with?("e:") && subject.nil?

        # the next time is set first: whatever happens in this run, it is not had twice
        x["runs"] = x["runs"].to_i + 1
        x["last"] = now.round(1)
        next_time(name, x, d)
        @system.save!
        result, why, took = go(name, x, d, subject)
        @system.tracer.timer(name, d, result, why: why, ms: took, subject: subject)
        result == "error" ? trouble(name, x, d) : @failed.delete(name)
        schedule(name) if @list[name].equal?(x)
      end

      def next_time(name, x, d)
        left = d["times"] ? d["times"].to_i - x["runs"] : nil
        if x["owe"].to_i.positive? && (left.nil? || left.positive?)
          x["owe"] -= 1
          x["next"] = (now + SPREAD).round(2)
        elsif x["every"] && (left.nil? || left.positive?)
          x.delete("owe")
          after = (x.delete("then") || (x["next"].to_f + x["every"])).to_f
          # (never a heap of runs because the server was slow)
          after = now + x["every"] if after <= now
          x["next"] = after.round(2)
        else
          x["owner"].to_s.start_with?("e:") ? @list.delete(name) : over!(name, x)
        end
      end

      def go(name, x, d, subject)
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        ctx = Context.new(engine, source: "timer #{d.key}", actor: nil, subject: subject, data: { "timer" => d.key, "runs" => x["runs"] }, near: d.area, reach: d.reach,
                                  budget: Budget.new(@system.limit("max_actions", System::BUDGET).to_i))
        ctx.trace = {}
        ok, why = d["when"].nil? ? [true, nil] : ctx.check(d["when"])
        took = -> { (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0 }
        return ["condition", why, took.call] unless ok

        list = d["do"] || (d["script"] ? [{ "script" => d["script"] }] : [])
        done = list.empty? || @system.actions.run(ctx, list)
        Security::Guard.section("timer #{d.key}") { d.block.call(ctx, engine.api) } if done && d.block
        engine.events.publish(:logic_timer, timer: d.key, name: name, owner: subject, room: subject.respond_to?(:room) ? subject.room : nil, actor: nil, runs: x["runs"])
        done ? ["ran", nil, took.call] : ["undone", ctx.trace[:why], took.call]
      rescue StandardError, ScriptError, ScriptTimeout => e
        Log.exception(e, "timer #{name} (#{d.origin})")
        ["error", "#{e.class.name.split('::').last}: #{e.message}", took&.call]
      end

      def trouble(name, x, d)
        return if (@failed[name] += 1) < FAILURES || !@list[name].equal?(x) || x["over"]

        suspend!(name)
        x["why"] = "#{FAILURES} failures one after the other"
        Log.error("timer #{name} (#{d.origin}) is suspended after #{FAILURES} failures ('timer resume #{name}')")
      end

      # -- owners that come and go ----------------------------------------------------------------------

      # Destroyed for good: its timers go with it.
      def gone(entity)
        return if @list.empty? || entity.nil?

        ref = "e:#{entity.id}"
        names = @list.filter_map { |n, x| n if x["owner"] == ref }
        return if names.empty?

        names.each { |n| stop_task(n) && nil || @list.delete(n) }
        @system.stats[:timers_cleaned] += names.size
        @system.save!
      end

      def gone_owner(name, x) = x["who"] ? away!(name, x) : @list.delete(name)

      # A player who is not in the game: the time left is kept, or the moment
      # goes on by the clock, as the timer says for the server's own absence.
      def away!(name, x)
        stop_task(name)
        d = defs.get("timer", x["def"])
        x["away"] = now.round(1)
        x["left"] = [x["next"].to_f - now, 0.0].max.round(2) if (d&.[]("downtime") || "pause") == "pause"
        true
      end

      def left(character) = mine(character) { |name, x| away!(name, x) unless x["left"] || x["over"] }

      def came(character)
        mine(character) do |name, x|
          next unless (since = x.delete("away"))

          d = defs.get("timer", x["def"]) or next
          x["left"] ? x["next"] = (now + x.delete("left")).round(2) : come_back(name, x, d, since, now)
          schedule(name)
        end
      end

      def mine(character)
        ref = "e:#{character.id}"
        list = @list.select { |_, x| x["owner"] == ref }
        return if list.empty?

        list.each { |name, x| yield name, x }
        @system.save!
      end

      # Timers of players who never came back (half a year), and of things that
      # are not in the world.
      def orphans
        @list.select do |_, x|
          next false unless x["owner"].to_s.start_with?("e:")

          x["who"] ? now - x["away"].to_f > 180 * 86_400 && !x["away"].nil? : owner_of(x).nil?
        end.keys
      end

      def clean!
        orphans.each { |n| stop_task(n) && nil || @list.delete(n) }.tap { |l| @system.save! unless l.empty? }.size
      end

      # -- for people -----------------------------------------------------------------------------------

      def view(name)
        x = @list[name.to_s] or return nil
        d = defs.get("timer", x["def"])
        state = if x["over"] then "over"
                elsif x["away"] then "away"
                elsif x["left"] then "suspended"
                elsif d && !d.on? then "off"
                elsif @tasks.key?(name.to_s) then "running"
                else "waiting"
                end
        { "name" => name.to_s, "timer" => x["def"], "origin" => d&.origin, "owner" => x["who"] || x["owner"], "state" => state, "runs" => x["runs"],
          "made" => x["made"], "last" => x["last"], "every" => x["every"], "next" => (x["next"] unless x["left"] || x["over"]),
          "remaining" => x["over"] ? nil : (x["left"] || [x["next"].to_f - now, 0].max).round(1), "downtime" => d&.[]("downtime") || "pause", "times" => d&.[]("times"),
          "does" => d && (d["script"] ? "script #{d['script']}" : (d.block ? "code of #{d.pack}" : "#{Array(d['do']).size} action(s)")), "why" => x["why"] }.compact
      end

      def views = @list.keys.sort.map { |n| view(n) }
    end
  end
end
