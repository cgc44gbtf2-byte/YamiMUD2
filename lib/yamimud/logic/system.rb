# frozen_string_literal: true

module YamiMUD
  module Logic
    # Runs triggers and scripts, and keeps their counts (engine.logic).
    #
    # One subscription for each event that a trigger is on; without triggers
    # there is none, and nothing costs anything. What happens in one place is
    # looked up by that place, so a thousand triggers elsewhere cost nothing
    # either.
    class System
      OWNER = :logic
      FILE = "logic/state.json"
      MAX_DEPTH = 8        # triggers that set off triggers
      BUDGET = 200         # actions from one thing that happens
      PER_SECOND = 200     # runs of one trigger; more are left out
      BREAKER = 10         # failures one after the other: it is switched off
      # Where on the bus: after the engine's and the packs' own say (they may
      # refuse for free), before what counts as done.
      BEFORE = -60
      AFTER = -60
      PROP = "logic"       # a character's or thing's own counts
      HANG = "triggers"    # triggers a thing names itself

      attr_reader :engine, :defs, :timers, :actions, :tracer, :stats, :state
      attr_writer :clock

      def initialize(engine)
        @engine = engine
        @defs = Registry.new(nil, nil)
        @actions = Actions.new(self)
        @timers = Timers.new(self)
        @tracer = Tracer.new(self)
        @stats = Hash.new(0)
        @state = { "off" => {}, "n" => {} }
        @index = {}
        @hung = {}
        @depth = 0
        @running = {}
        @rate = {}
        @failures = Hash.new(0)
        @last = {}
        @loaded = false
      end

      def world = @engine.world
      def now = @clock ? @clock.call : Time.now.to_f
      def mono = @engine.scheduler.now
      def enabled? = @engine.config["logic.enabled"] != false
      def active? = @started && enabled? && !@defs.empty?
      def limit(key, default) = (@engine.config["logic.#{key}"] || default)

      # -- definitions ----------------------------------------------------------------------------------

      def start
        load!
        @started = true
        rebuild!
        ev = @engine.events
        ev.unsubscribe_owner(OWNER)
        ev.subscribe(:entity_destroyed, owner: OWNER, priority: -200) { |e| @timers.gone(e[:entity]) }
        ev.subscribe(:character_logout, owner: OWNER, priority: -200) { |e| @timers.left(e[:character]) if e[:character] }
        %i[character_login character_restored].each { |n| ev.subscribe(n, owner: OWNER, priority: -200) { |e| @timers.came(e[:character]) if e[:character] } }
        ev.subscribe(:saving_all, owner: OWNER) { saving }
      end

      def definitions_changed! = rebuild!

      # Definitions have changed: a pack was loaded, a draft published.
      # Counts and running timers stay; those of definitions that are gone go.
      def rebuild!
        return unless @started && world
        return if @engine.loader&.reloading # (once it is done)

        @defs = enabled? ? Registry.new(@engine.content, world, before: @defs) : Registry.new(nil, nil)
        @actions.custom = @defs.custom
        index!
        subscribe!
        @timers.reconcile!
        @defs.problems.each { |p| Log.warn("logic: #{p}") } if @defs.problems != @told_problems
        @told_problems = @defs.problems
      end

      def rule(id, near: nil) = @defs.get("rule", id, near: near)
      def script(id, near: nil) = @defs.get("action_script", id, near: near)
      def trigger(id, near: nil) = @defs.get("trigger", id, near: near)

      def index!
        @index = {} # bus event => place => [triggers]
        @hung = {}  # bus event => key => trigger, for things that name it themselves
        @kinds = {} # bus event => the kinds of place that are used
        @defs.each("trigger") do |t|
          next unless t.on?

          d, own = Events.find(t["on"])
          t_ = Live.new(t, d, own)
          Array(t["attach"]).each { |p| ((@index[d.bus] ||= {})[p] ||= []) << t_ }
          (@hung[d.bus] ||= {})[t.key] = t_ if Array(t["attach"]).empty?
        end
        @index.each { |bus, places| @kinds[bus] = places.keys.map { |p| p.split(":", 2).first }.uniq }
      end

      # A trigger with its event looked up.
      Live = Struct.new(:defn, :event, :custom) do
        def key = defn.key
        def priority = defn["priority"].to_i
      end

      def subscribe!
        ev = @engine.events
        buses = (@index.keys + @hung.keys).uniq
        old = @buses || []
        (old - buses).each { |b| ev.unsubscribe_owner(:"#{OWNER}_#{b}") }
        (buses - old).each do |b|
          before = Events::DEFS.each_value.find { |d| d.bus == b }&.before
          ev.subscribe(b, owner: :"#{OWNER}_#{b}", priority: before ? BEFORE : AFTER) { |e| happened(e) }
        end
        @buses = buses
      end

      def before?(event) = Events::DEFS.each_value.any? { |d| d.bus == event.name && d.before }

      # -- something happens ----------------------------------------------------------------------------

      def happened(e)
        return unless enabled?

        found = matching(e)
        return if found.empty?

        if @depth >= MAX_DEPTH
          @stats[:too_deep] += 1
          return @tracer.note(found.first[0], nil, "too_deep", why: "triggers set off triggers more than #{MAX_DEPTH} deep")
        end
        outer = @budget
        @budget ||= Budget.new(limit("max_actions", BUDGET).to_i)
        @depth += 1
        found.sort_by { |t, *| [-t.priority, t.key] }.each do |t, subject, place|
          break if e.cancelled?
          break if run(t, e, subject, place) == :stop
        end
      ensure
        if found && !found.empty?
          @depth -= 1 if @depth.positive?
          @budget = outer
        end
      end

      # [trigger, subject, place] for what this event is about, each trigger once.
      def matching(e)
        out = {}
        Events::DEFS.each_value.select { |d| d.bus == e.name }.each do |d|
          next unless d.fits?(e)

          named(e, d, out)
          places = @index[e.name] or next
          kinds = @kinds[e.name]
          (places["world"] || []).each { |t| take(out, t, d, e, d.role(e, :subject), "world") }
          room = room_of(e, d)
          Places.of_room(@engine, room, kinds).each { |p| (places[p] || []).each { |t| take(out, t, d, e, room, p) } }
          ex = kinds.include?("exit") ? d.role(e, :exit) : nil
          (places["exit:#{room.id}/#{ex.direction}"] || []).each { |t| take(out, t, d, e, room, "exit:#{room.id}/#{ex.direction}") } if ex && room
          things(e, d).each { |x| Places.of_thing(@engine, x, kinds).each { |p| (places[p] || []).each { |t| take(out, t, d, e, x, p) } } }
          witnesses(e, d, room, kinds).each { |x| Places.of_thing(@engine, x, kinds).each { |p| (places[p] || []).each { |t| take(out, t, d, e, x, p) } } } if d.seen && room
          NAMED.each do |kind, key|
            next unless kinds.include?(kind) && e[key].is_a?(String)

            (places["#{kind}:#{e[key]}"] || []).each { |t| take(out, t, d, e, d.role(e, :subject), "#{kind}:#{e[key]}") }
          end
        end
        out.values
      end

      # Who and what else is in the room, if there are triggers for such.
      SEEING = %w[npc item companion vehicle mechanism].freeze
      def witnesses(e, d, room, kinds) = (kinds & SEEING).empty? ? [] : room.contents.reject { |x| x.is_a?(Character) } - things(e, d)

      # Events that say by its id what they are about.
      NAMED = { "deposit" => :deposit, "territory" => :territory, "property" => :property, "structure" => :blueprint }.freeze

      # A thing that names triggers itself: entity["triggers"] = ["bell"].
      def named(e, d, out)
        hung = @hung[e.name] or return
        room = room_of(e, d)
        ([room] + things(e, d) + (d.seen && room ? room.contents - things(e, d) : [])).compact.each do |x|
          list = x[HANG]
          next unless list.is_a?(Array)

          near = home(x)
          list.each { |key| (t = hung[key] || (near && hung["#{near}:#{key}"])) && take(out, t, d, e, x, "itself") }
        end
      end

      # The area whose own names a thing may use without the area's key.
      def home(x) = x.is_a?(Room) ? x.area&.key : (x.respond_to?(:proto_id) ? x.proto_id.to_s[/\A[^:]+(?=:)/] : nil)

      def take(out, t, d, e, subject, place)
        return unless t.event.equal?(d) && !out.key?(t.key)
        return if t.custom && t.custom != e[:name].to_s

        out[t.key] = [t, subject, place]
      end

      def things(e, d) = %i[subject target item actor].filter_map { |r| (x = d.role(e, r)).is_a?(Entity) && !x.is_a?(Room) ? x : nil }.uniq(&:object_id)

      def room_of(e, d)
        r = d.role(e, :room)
        r = world.room(r) if r.is_a?(String)
        return r if r.is_a?(Room)

        %i[subject actor target].each { |k| (x = d.role(e, k)).respond_to?(:room) && (return x.room if x.room) }
        nil
      end

      # -- one trigger ----------------------------------------------------------------------------------

      def run(t, e, subject, place)
        d = t.event
        defn = t.defn
        actor = d.role(e, :actor)
        return if off?(defn.key)
        return unless whose?(defn, actor)

        ctx = Context.new(@engine, source: "trigger #{defn.key}", actor: actor, subject: subject, target: d.role(e, :target), item: d.role(e, :item), room: room_of(e, d),
                                   event: e, data: values(d, e, place), near: defn.area, reach: defn.reach, depth: @depth, budget: @budget)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result, why = attempt(t, ctx, e)
        took = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000.0
        @tracer.note(t, ctx, result, why: why, ms: took, place: place)
        ctx.stopped && result == "ran" && !e.cancelled? ? :stop : nil
      end

      def values(d, e, place)
        v = d.values(e).merge("at" => place)
        v.merge!(e[:data].to_h { |k, x| [k.to_s, Events.plain(x)] }) if d.name == "custom" && e[:data].is_a?(Hash)
        v
      end

      def whose?(defn, actor)
        case defn["who"] || "players"
        when "anyone" then true
        when "npcs" then !actor.is_a?(Character)
        else actor.nil? || actor.is_a?(Character)
        end
      end

      # [what came of it, why]
      def attempt(t, ctx, e)
        defn = t.defn
        mine = [defn.key, ctx.subject&.object_id]
        return ["recursion", "it is running already"] if @running[mine]
        return ["too_often", "more than #{PER_SECOND} times a second"] unless rate?(defn.key)

        counts = tally(defn, ctx)
        return ["limit", "it has run #{counts['n']} times"] if spent?(defn, counts)
        if defn["cooldown"] && counts["at"] && (left = counts["at"] + defn["cooldown"].to_f - now).positive?
          return ["cooldown", "#{left.ceil} s left"]
        end
        return ["chance", nil] if defn["chance"] && rand * 100 >= defn["chance"].to_f

        ctx.data["trigger_count"] = counts["n"].to_i + 1
        ok, why = defn["when"].nil? ? [true, nil] : ctx.check(defn["when"])
        ok ? go(t, ctx, counts, mine) : refuse(defn, ctx, e, why)
      end

      def go(t, ctx, counts, mine)
        defn = t.defn
        @running[mine] = true
        ctx.trace = {}
        done = begin
          @engine.economy.atomic do
            # counted first, and in the same unit as what it gives: what fails
            # is not counted, and what is counted cannot be had twice
            count!(defn, ctx, counts)
            ok = @actions.run(ctx, defn["do"] || [])
            raise Undone unless ok

            Security::Guard.section("trigger #{defn.key}") { defn.block.call(ctx, @engine.api) } if defn.block
            true
          end
        rescue Undone
          false
        end
        return failed(defn, ctx, ctx.trace[:why]) unless done

        @failures.delete(defn.key)
        @stats[:ran] += 1
        say(defn, ctx, "success")
        ["ran", nil]
      rescue ValidationError => e
        failed(defn, ctx, e.message)
      rescue StandardError, ScriptError, ScriptTimeout => e
        broken(defn, e)
      ensure
        @running.delete(mine)
      end

      class Undone < StandardError; end

      # An action refused: nothing of it has happened. That is an answer, not
      # a fault of the definition ("they cannot pay").
      def failed(defn, ctx, why)
        @stats[:undone] += 1
        say(defn, ctx, "failure") || (ctx.actor.is_a?(Character) && why && defn["do"] && ctx.data["say_why"] && ctx.actor.send_text(why))
        ["undone", why]
      end

      def broken(defn, e)
        @stats[:errors] += 1
        n = (@failures[defn.key] += 1)
        Log.exception(e, "trigger #{defn.key} (#{defn.origin})")
        if n >= BREAKER
          switch!(defn, false, why: "#{BREAKER} failures one after the other")
          Log.error("trigger #{defn.key} (#{defn.origin}) is switched off after #{BREAKER} failures one after the other ('trigger enable #{defn.key}')")
        end
        ["error", "#{e.class.name.split('::').last}: #{e.message}"]
      end

      # The condition does not hold.
      def refuse(defn, ctx, e, why)
        told = say(defn, ctx, "failure")
        if defn["refuse"]
          e.cancel!(ANSI.strip(told || "You cannot do that#{": #{why}" if why}."))
          @stats[:refused] += 1
        end
        if defn["else"]
          ctx.trace = {}
          return ["undone", ctx.trace[:why]] unless @actions.run(ctx, defn["else"])
        end
        [defn["refuse"] ? "refused" : "condition", why]
      end

      # What they and the others in the room are told. The text they got, or nil.
      # (Before something happens the refusal itself is the text: EventBus cancel.)
      def say(defn, ctx, how)
        others = defn["#{how}_others"]
        ctx.room&.broadcast(ctx.text(others), except: ctx.actor) if others
        text = defn[how] or return nil
        t = ctx.text(text, viewer: ctx.actor)
        quiet = how == "failure" && defn["refuse"] # (whoever asked tells them why it was refused)
        ctx.actor.send_text(t) if !quiet && ctx.actor.respond_to?(:send_text)
        t
      end

      def rate?(key)
        s = mono.to_i
        r = @rate[key]
        r = @rate[key] = [s, 0] if r.nil? || r[0] != s
        r[1] += 1
        r[1] <= PER_SECOND
      end

      # -- counts ---------------------------------------------------------------------------------------

      # How often and when: of each character or thing in its own properties,
      # so it is saved in one file with what it got; of all in the state file.
      def tally(defn, ctx)
        by_each = counting(defn, "limit_for") == "each" || counting(defn, "cooldown_for") == "each"
        own = by_each && ctx.actor.is_a?(Entity) ? (ctx.actor[PROP] || {})[defn.key] : nil
        all = @state["n"][defn.key]
        n = counting(defn, "limit_for") == "each" ? own&.first.to_i : all&.first.to_i
        at = counting(defn, "cooldown_for") == "each" ? recent(defn, ctx, own) : all&.last
        { "n" => n, "at" => at }
      end

      def counting(defn, key) = (defn[key] || "each").to_s
      def limited?(defn) = defn["once"] || defn["limit"]
      def spent?(defn, counts) = limited?(defn) && counts["n"] >= (defn["once"] ? 1 : defn["limit"].to_i)

      # A cooldown of less than a minute is not worth a place in the file.
      def recent(defn, ctx, own)
        own ? own.last : @last[[defn.key, ctx.actor&.id]]
      end

      def count!(defn, ctx, _counts)
        t = now.round(1)
        a = ctx.actor.is_a?(Entity) ? ctx.actor : nil
        if a && ((limited?(defn) && counting(defn, "limit_for") == "each") || (defn["cooldown"].to_f >= 60 && counting(defn, "cooldown_for") == "each"))
          was = a[PROP]
          @engine.economy.on_rollback { a[PROP] = was }
          h = (was || {}).dup
          h[defn.key] = [h[defn.key]&.first.to_i + 1, t]
          a[PROP] = h
          world.mark_dirty(a)
        elsif defn["cooldown"]
          key = [defn.key, a&.id]
          before = @last[key]
          @engine.economy.on_rollback { before ? @last[key] = before : @last.delete(key) }
          @last[key] = t
        end
        old = @state["n"][defn.key]
        @engine.economy.on_rollback { old ? @state["n"][defn.key] = old : @state["n"].delete(defn.key) }
        @state["n"][defn.key] = [old&.first.to_i + 1, t]
        # (all of them count, but only what limits something has to be on disk at once)
        (limited?(defn) || defn["cooldown"].to_f >= 60) && %w[limit_for cooldown_for].any? { |k| counting(defn, k) == "all" } ? save! : touch!
      end

      # Starts somebody's count again (staff).
      def forget_count!(defn, who = nil)
        if who
          h = (who[PROP] || {}).dup
          h.delete(defn.key)
          who[PROP] = h.empty? ? nil : h
          world.mark_dirty(who)
        end
        @state["n"].delete(defn.key) unless who
        @last.delete_if { |(k, id), _| k == defn.key && (who.nil? || id == who.id) }
        save!
      end

      def off?(key) = @state["off"].key?(key)

      def switch!(defn, on, by: nil, why: nil)
        on ? @state["off"].delete(defn.key) : @state["off"][defn.key] = { "at" => now.round, "by" => by, "why" => why }.compact
        @failures.delete(defn.key) if on
        save!
      end

      # -- things that name their triggers --------------------------------------------------------------

      def hang(entity, key)
        t = trigger(key) or raise ValidationError, "There is no trigger #{key}."
        raise ValidationError, "#{key} is at #{Array(t['attach']).join(', ')} already; only triggers without a place (attach) are given to things." unless Array(t["attach"]).empty?

        list = Array(entity[HANG])
        raise ValidationError, "#{entity.name} has it already." if list.include?(t.key)
        raise ValidationError, "At most 20 for one thing." if list.size >= 20

        entity[HANG] = list + [t.key]
        world.mark_dirty(entity)
        t
      end

      def unhang(entity, key)
        list = Array(entity[HANG])
        raise ValidationError, "#{entity.name} has no trigger #{key}." unless list.include?(key.to_s)

        entity[HANG] = (list - [key.to_s]).then { |l| l.empty? ? nil : l }
        world.mark_dirty(entity)
      end

      # Every trigger at a thing or a room, with how it comes to be there.
      def at(entity)
        room = entity.is_a?(Room) ? entity : nil
        kinds = Places::KINDS.keys
        places = room ? Places.of_room(@engine, room, kinds) : Places.of_thing(@engine, entity, kinds)
        out = []
        @defs.each("trigger") do |t|
          Array(t["attach"]).each { |p| out << [t, p] if places.include?(p) || (room && p.start_with?("exit:#{room.id}/")) }
        end
        Array(entity[HANG]).each { |k| (t = trigger(k, near: home(entity))) ? out << [t, "itself"] : nil }
        out
      end

      # -- running things from outside ------------------------------------------------------------------

      # A script, for the script API, staff and timers. true, or false with the
      # reason in ctx.trace[:why].
      def run_script(id, actor: nil, subject: nil, target: nil, room: nil, data: nil, near: nil, source: nil, depth: 0, quiet: true)
        s = script(id, near: near) or raise ValidationError, "There is no script #{id}."
        ctx = Context.new(@engine, source: source || "script #{s.key}", actor: actor, subject: subject, target: target, room: room, data: data, near: s.area || near, reach: s.reach,
                                   depth: depth, budget: @budget || Budget.new(limit("max_actions", BUDGET).to_i))
        ctx.trace = {}
        [@actions.run(ctx, [{ "script" => s.key }], quiet: quiet), ctx]
      end

      # Actions as data from trusted code (ScriptAPI#act): checked like a
      # record's, then all or nothing. Raises ValidationError.
      def act(actions, actor: nil, subject: nil, target: nil, item: nil, room: nil, data: {})
        list = actions.is_a?(Hash) ? [actions] : Array(actions)
        list = Gear.json_value(list, "actions")
        Actions.validate!(list, "actions", custom: @defs.custom)
        ctx = Context.new(@engine, source: "script", actor: actor, subject: subject, target: target, item: item, room: room, data: Gear.json_value(data || {}, "data"),
                                   depth: @depth, budget: @budget || Budget.new(limit("max_actions", BUDGET).to_i))
        ctx.trace = {}
        @actions.run(ctx, list, quiet: false)
      end

      def publish_custom(name, ctx, data)
        @engine.events.publish(:custom_event, name: name.to_s, data: data, actor: ctx&.actor, subject: ctx&.subject, target: ctx&.target, room: ctx&.room)
      end

      # -- what is kept ---------------------------------------------------------------------------------

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @engine.store.read_json(FILE) || {}
        @state = { "off" => hash(doc["off"]), "n" => hash(doc["n"]) }
        @timers.load!(hash(doc["timers"]), doc["at"].to_f)
        @loaded = true
      end

      def hash(h) = h.is_a?(Hash) ? h : {}

      def to_doc
        { "format" => 1, "at" => now.round(1), "off" => @state["off"], "n" => @state["n"], "timers" => @timers.to_h }
      end

      # With the next snapshot, which comes soon.
      def save!
        @touched = false
        world.queue_write(FILE, -> { to_doc })
      end

      # With the next full save (only counts that nothing depends on).
      def touch! = @touched = true
      def saving = (save! if @touched || @timers.any?)

      # (Engine#tidy_up!)
      def tidy(sweep)
        t = now
        sweep.drop(@last) { |(key, _), at| (d = @defs.get("trigger", key)).nil? || at + d["cooldown"].to_f < t }
        sweep.drop(@rate) { |_, r| r[0] < mono.to_i - 1 }
        sweep.drop(@failures) { |key, _| @defs.get("trigger", key).nil? }
        sweep.drop(@state["n"]) { |key, _| @defs.get("trigger", key).nil? && !kept?(key) }
      end

      # The counts of a pack that is not there for the moment are kept for a month.
      def kept?(key) = (@state["n"][key]&.last.to_f > now - (30 * 86_400))

      def stats_h
        { "enabled" => enabled?, "rules" => @defs.all("rule").size, "triggers" => @defs.all("trigger").size, "scripts" => @defs.all("action_script").size,
          "timers" => @defs.all("timer").size, "running_timers" => @timers.size, "off" => @state["off"].size, "events" => (@buses || []).size, "problems" => @defs.problems.size }
          .merge(@stats.transform_keys(&:to_s))
      end
      alias summary stats_h
    end
  end
end
