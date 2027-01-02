# frozen_string_literal: true

module YamiMUD
  module Logic
    # What a trigger, a timer or a script may do, as data: a list of actions,
    # each an object whose first known key names it.
    #
    #   [{"tell": "The floor shakes."}, {"door": "mill:yard/north", "do": "open"},
    #    {"if": {"has": "mill:key"}, "then": [...], "else": [...]}]
    #
    # There is no way from here to files, the network, the system or Ruby: an
    # action is one of this table, or one that a content pack registered with
    # trigger_action (trusted code). Each calls the service a command would.
    #
    # A list is all or nothing. First every action is checked (is there such a
    # thing, can they pay); then all run in one unit of the economy. If one
    # fails, money, items and whatever else the actions before it changed go
    # back, and nobody is told anything.
    class Actions
      # args: what the value is; level: who may use it in a record
      # (:build, or :admin for what reaches beyond one area); doc: for the
      # Studio and the documents; opts: what else may stand beside it.
      Spec = Struct.new(:name, :args, :opts, :level, :doc, :pack, :block, keyword_init: true)

      WHO = { "who" => "actor (unless given), subject, target, owner" }.freeze
      KIND = "what kind of message it is (environment, quests...)"
      TABLE = {
        # -- telling
        "tell" => [:text, WHO.merge("kind" => KIND), "tells one of them a text"],
        "echo" => [:text, { "room" => "a room's id (here, unless given)", "except" => "a role that does not get it", "kind" => KIND }, "tells everybody in the room"],
        "say" => [:text, { "who" => "subject (unless given) or target" }, "has an NPC say something"],
        "emote" => [:text, { "who" => "subject (unless given) or target" }, "has an NPC do something (\"nods.\")"],
        "announce" => [:text, { "scope" => "area:x or zone:x (the trigger's own area, unless given); \"world\" for everybody", "outdoors" => "true: only those outside", "kind" => KIND }, "tells everybody in an area or zone"],
        # -- the world
        "spawn" => [:proto, { "into" => "actor, here or a room's id (here, unless given)", "limit" => "no more of them from here at one time (1)" }, "makes an NPC or an item"],
        "destroy" => [:role, {}, "removes the subject, target or item for good (never a character)"],
        "move" => [:room, WHO.merge("silent" => "true: nobody is told"), "puts somebody into a room"],
        "door" => [:way, { "do" => "open, close, lock, unlock or toggle" }, "opens or closes a way (\"room:id/north\")"],
        "mechanism" => [:proto, { "state" => "the state it gets", "room" => "a room's id (here, unless given)" }, "sets a mechanism"],
        "signal" => [:text, { "value" => "what the mechanisms that listen hear" }, "sends a signal on a channel of mechanisms"],
        "condition" => [:text, { "scope" => "here (unless given), room:x, area:x or zone:x", "value" => "true or a strength", "seconds" => "for how long" }, "puts a place into a condition (flooded, dark...)"],
        "clear_condition" => [:text, { "scope" => "as above" }, "ends a condition of a place"],
        "weather" => [:text, { "scope" => "zone:x or area:x" }, "changes the weather", :admin],
        # -- people
        "resource" => [:text, WHO.merge("add" => "how much; less than nothing takes", "set" => "or: the value it gets"), "changes a resource"],
        "heal" => [:number, WHO, "gives health back"],
        "hurt" => [:number, WHO.merge("text" => "what they are told"), "takes health; at none left combat's rules decide what follows"],
        "state" => [:text, WHO.merge("seconds" => "for how long"), "gives a combat state (stunned, blessed...)"],
        "clear_state" => [:text, WHO, "ends a combat state"],
        "modifier" => [:json, WHO.merge("seconds" => "for how long"), "changes a statistic for a while ({\"stat\", \"op\", \"value\"})"],
        "clear_modifier" => [:text, WHO, "ends such a change by its source"],
        "perform" => [:text, { "who" => "subject (unless given) or actor", "on" => "target or actor" }, "has somebody use an ability"],
        "flag" => [:text, WHO, "gives a flag"], "clear_flag" => [:text, WHO, "takes a flag"],
        "set" => [:json, WHO, "sets values of theirs that conditions can ask for ({\"visits\": 3}; \"+1\" adds)"],
        "skill_xp" => [:json, WHO, "gives experience in proficiencies ({\"swimming\": 20})", :admin],
        # -- things and money
        "give" => [:proto, WHO.merge("count" => "how many (1)"), "gives an item"],
        "take" => [:proto, WHO.merge("count" => "how many (1)", "to" => "subject: it gets them"), "takes an item; nothing happens if they have too few"],
        "money" => [:json, WHO, "gives money ({\"crowns\": 5}); less than nothing takes it"],
        "reputation" => [:json, WHO, "changes standing ({\"guild\": 10})"],
        # -- quests and talk
        "quest" => [:text, { "do" => "accept, complete or abandon" }, "takes up, completes or gives up a quest for them"],
        "progress" => [:text, {}, "counts a visit: or talk: objective as done (\"visit:town:well\")"],
        "dialogue" => [:role, {}, "has an NPC begin its dialogue with them (\"subject\")"],
        # -- this system
        "script" => [:text, {}, "runs an action script"],
        "timer" => [:text, { "do" => "start (unless given), restart, stop, suspend or resume", "for" => "subject, actor or here: a timer of its own for each", "seconds" => "another first time" }, "starts or stops a timer"],
        "trigger" => [:text, { "do" => "enable or disable" }, "switches a trigger on or off"],
        "event" => [:text, { "data" => "values for whoever hears it" }, "publishes an event of the game's own (custom_event)"],
        # -- what happens next
        "if" => [:cond, { "then" => "actions", "else" => "actions" }, "does one or the other"],
        "choose" => [:lists, {}, "one of several lists, by chance"],
        "cancel" => [:text, {}, "before something happens: refuses it, and says this"],
        "stop" => [:bool, {}, "nothing after this, and no trigger after this one"]
      }.freeze
      SPECS = TABLE.to_h { |n, (args, opts, doc, level)| [n, Spec.new(name: n, args: args, opts: opts, doc: doc, level: level || :build)] }.freeze
      # May stand beside any of them.
      COMMON = { "when" => "only if this condition holds", "chance" => "percent" }.freeze
      MAX_LIST = 50
      MAX_NEST = 6
      # An area's or a zone's own records change what is theirs; these take a place.
      PLACED = %w[door move mechanism condition clear_condition announce spawn weather progress].freeze

      attr_reader :system

      def initialize(system)
        @system = system
        @custom = {}
      end

      def engine = @system.engine
      def world = engine.world
      def eco = engine.economy
      def rpg = engine.rpg

      # trigger_action(:name) of a pack: trusted Ruby under a name.
      def custom=(list)
        @custom = list
      end

      def spec(name) = SPECS[name] || @custom[name]
      def all = SPECS.merge(@custom)

      def self.verb(action, more = {}) = action.keys.map(&:to_s).find { |k| SPECS.key?(k) || more.key?(k) }

      # -- checking a definition ------------------------------------------------------------------------

      # Raises ValidationError, saying where. area: of an area's own record.
      def self.validate!(list, what = "do", area: nil, admin: true, custom: {}, nest: 0)
        raise ValidationError, "#{what} is a list of actions" unless list.is_a?(Array)
        raise ValidationError, "#{what}: at most #{MAX_LIST} actions" if list.size > MAX_LIST
        raise ValidationError, "#{what}: nested too deeply" if nest > MAX_NEST

        list.each_with_index { |a, i| check_action!(a, "#{what}[#{i + 1}]", area, admin, custom, nest) }
        list
      end

      def self.check_action!(a, at, area, admin, custom, nest)
        raise ValidationError, "#{at} is an object, like {\"tell\": \"Hello.\"}" unless a.is_a?(Hash) && !a.empty?

        a = a.transform_keys(&:to_s)
        name = verb(a, custom) or raise ValidationError, "#{at}: no such action '#{a.keys.first}' (known: #{(SPECS.keys + custom.keys).join(', ')})"
        sp = SPECS[name] || custom[name]
        raise ValidationError, "#{at}: '#{name}' reaches beyond one area; only an administrator may use it, in a global record" if sp.level == :admin && !admin

        bad = a.keys - [name] - sp.opts.keys - COMMON.keys
        raise ValidationError, "#{at} (#{name}): unknown #{bad.join(', ')}#{" (known: #{sp.opts.keys.join(', ')})" unless sp.opts.empty?}" unless bad.empty? || sp.pack

        v = a[name]
        check_value!(sp.args, v, "#{at} (#{name})")
        YamiMUD::Gear::Conditions.validate!(a["when"], "#{at} when") if a.key?("when")
        raise ValidationError, "#{at}: chance is 0 to 100" if a.key?("chance") && !a["chance"].to_f.between?(0, 100)
        raise ValidationError, "#{at} (door): do is open, close, lock, unlock or toggle" if name == "door" && !%w[open close lock unlock toggle].include?(a["do"])
        raise ValidationError, "#{at} (mechanism): which state?" if name == "mechanism" && a["state"].to_s.empty?

        case name
        when "if"
          raise ValidationError, "#{at} (if): then, else or both" unless a["then"] || a["else"]

          %w[then else].each { |k| validate!(a[k], "#{at}.#{k}", area: area, admin: admin, custom: custom, nest: nest + 1) if a[k] }
        when "choose" then v.each_with_index { |l, i| validate!(l, "#{at}.choose[#{i + 1}]", area: area, admin: admin, custom: custom, nest: nest + 1) }
        end
        inside!(name, a, at, area) if area && PLACED.include?(name)
      end

      def self.check_value!(type, v, at)
        ok = case type
             when :text then v.is_a?(String) && !v.strip.empty? && v.size <= 1000
             when :number then v.is_a?(Numeric) && v.to_f.finite? && v >= 0
             when :proto then ID.ref?(v.to_s)
             when :room then ID.ref?(v.to_s)
             when :way then v.to_s.match?(%r{\A[a-z0-9_]+:[a-z0-9_]+/[a-z]+\z})
             when :role then %w[subject target item actor].include?(v.to_s)
             when :json then v.is_a?(Hash) && !v.empty?
             when :lists then v.is_a?(Array) && v.size.between?(1, 20) && v.all?(Array)
             when :cond then YamiMUD::Gear::Conditions.validate!(v, at) || true
             when :bool then [true, false].include?(v)
             else true
             end
        raise ValidationError, "#{at}: #{WANTED[type]}" unless ok
      end
      WANTED = { text: "a text of up to 1,000 characters", number: "a number, not below 0", proto: "a prototype's id, like town:lamp", room: "a room's id, like town:square",
                 way: "a room and a direction, like town:square/north", role: "subject, target, item or actor", json: "an object", lists: "1 to 20 lists of actions",
                 cond: "a condition", bool: "true or false" }.freeze

      # An area's record stays in its area, a zone's in its zone (people may be
      # sent elsewhere by whoever builds the ways, not by a trigger).
      def self.inside!(name, a, at, area)
        where = case name
                when "door" then a["door"].to_s.split(":").first
                when "move" then a["move"].to_s.split(":").first
                when "progress" then a["progress"].to_s.split(":")[1]
                when "mechanism", "spawn" then (a["room"] || a["into"]).to_s.then { |r| r.include?(":") ? r.split(":").first : nil }
                else
                  s = a["scope"].to_s
                  return if s.start_with?("zone:") && area.zone?(s.delete_prefix("zone:"))

                  s.empty? || s == "here" ? nil : (s.start_with?("area:") ? s.split(":", 2).last : (s.start_with?("room:") ? s.split(":")[1] : "(#{s})"))
                end
        return if where.nil? || area.area?(where)

        raise ValidationError, "#{at} (#{name}): #{area.what == 'area' ? 'an' : 'a'} #{area.what}'s record changes its own #{area.what} only (#{area}, not #{where})"
      end

      # -- running --------------------------------------------------------------------------------------

      # Everything or nothing. true; false when a check or an action refused
      # (ctx.trace[:why] says it), with everything back as it was.
      def run(ctx, list, quiet: true)
        list = Array(list)
        return true if list.empty?

        plan = check_all(ctx, list)
        return true if ctx.dry

        late = []
        eco.atomic { plan.each { |a| perform(ctx, a, late) || break } }
        late.each(&:call)
        true
      rescue ValidationError => e
        ctx.trace[:why] = e.message if ctx.trace
        raise unless quiet

        false
      end

      # What a list would do, in words, with nothing done (the Studio's dry run).
      def preview(ctx, list)
        ctx.dry = true
        check_all(ctx, Array(list)).map { |a| describe(ctx, a) }
      end

      # Which actions run (conditions, chance, branches) and that each can.
      def check_all(ctx, list)
        list.flat_map do |a|
          a = a.transform_keys(&:to_s)
          next [] if a.key?("when") && !ctx.check(a["when"])[0]
          next [] if a.key?("chance") && rand * 100 >= a["chance"].to_f

          name = self.class.verb(a, @custom) or raise ValidationError, "no such action '#{a.keys.first}'"
          ctx.budget&.spend!
          case name
          when "if" then check_all(ctx, a[ctx.check(a["if"])[0] ? "then" : "else"] || [])
          when "choose" then check_all(ctx, a["choose"].sample || [])
          when "script"
            s = @system.script(a["script"], near: ctx.near) or raise ValidationError, "there is no script #{a['script']}"
            raise ValidationError, "scripts call each other too deeply" if ctx.depth >= System::MAX_DEPTH

            kid = ctx.child("script #{s.id}")
            ok, why = s["when"] ? ctx.check(s["when"]) : [true, nil]
            ok ? check_all(kid, s["do"] || []) : (s["else"] ? check_all(kid, s["else"]) : raise(ValidationError, why.to_s))
          else
            send(:"check_#{name}", ctx, a) if respond_to?(:"check_#{name}", true)
            [a.merge("__" => name)]
          end
        end
      end

      def perform(ctx, a, late)
        name = a["__"]
        return true if ctx.stopped

        if (own = @custom[name])
          Security::Guard.section("trigger_action #{name}") { own.block.call(ctx, a[name], engine.api) }
          return true
        end
        if TOLD.include?(name) # (nobody hears of what is then taken back)
          late << -> { send(:"do_#{name}", ctx, a) }
        else
          send(:"do_#{name}", ctx, a)
        end
        !ctx.stopped
      end
      # Done when everything else has worked out: words, and what leads to other runs.
      TOLD = %w[tell echo say emote announce dialogue event perform hurt timer].freeze

      def describe(ctx, a)
        name = a["__"]
        v = a[name]
        rest = a.except("__", name, "when", "chance").map { |k, x| "#{k} #{x.is_a?(Hash) || x.is_a?(Array) ? JSON.generate(x) : x}" }
        shown = v.is_a?(String) && spec(name).args == :text ? ANSI.strip(ctx.text(v)) : (v.is_a?(String) ? v : JSON.generate(v))
        "#{name}: #{shown}#{" (#{rest.join(', ')})" unless rest.empty?}"
      end

      private

      def undo(&) = eco.on_rollback(&)

      def who!(ctx, a, default = "actor")
        ctx.role(a["who"] || default) or raise ValidationError, "nobody is the #{a['who'] || default} here"
      end

      def character!(ctx, a, default = "actor")
        e = who!(ctx, a, default)
        e.is_a?(Character) ? e : raise(ValidationError, "the #{a['who'] || default} is not a player's character")
      end

      def proto!(ref) = world.prototype(ref.to_s) || raise(ValidationError, "there is no prototype #{ref}")
      def room!(ctx, ref) = (ref.nil? || ref.to_s == "here" ? ctx.room : world.room(ref.to_s)) || raise(ValidationError, "there is no room #{ref || 'here'}")

      def scope(ctx, given)
        return "room:#{room!(ctx, nil).id}" if given.nil? || given.to_s == "here"

        given.to_s
      end

      # -- telling
      def do_tell(ctx, a)
        e = ctx.role(a["who"] || "actor")
        of_kind(a) { e.send_text(ctx.text(a["tell"], viewer: e)) if e.respond_to?(:send_text) }
      end

      def of_kind(a, &) = a["kind"] ? Presentation::MessageKinds.as(a["kind"].to_s, &) : yield

      def do_echo(ctx, a) = of_kind(a) { room!(ctx, a["room"]).broadcast(ctx.text(a["echo"]), except: a["except"] && ctx.role(a["except"])) }
      def check_echo(ctx, a) = room!(ctx, a["room"])

      def check_say(ctx, a) = npc!(ctx, a)
      def check_emote(ctx, a) = npc!(ctx, a)
      def do_say(ctx, a) = engine.api.say(npc!(ctx, a), ctx.text(a["say"]))
      def do_emote(ctx, a) = engine.api.emote(npc!(ctx, a), ctx.text(a["emote"]))

      def npc!(ctx, a)
        e = who!(ctx, a, "subject")
        raise ValidationError, "nobody speaks for a player's character" if e.is_a?(Character)

        e.respond_to?(:room) ? e : raise(ValidationError, "it cannot speak")
      end

      def do_announce(ctx, a)
        sc = a["scope"] || (ctx.near ? "area:#{ctx.near}" : (ctx.room&.area && "area:#{ctx.room.area.key}"))
        of_kind({ "kind" => a["kind"] || "environment" }) { engine.world_events.tell_scope(sc == "world" ? nil : sc, ctx.text(a["announce"]), outdoors: a["outdoors"]) }
      end

      # -- the world
      def check_spawn(ctx, a)
        p = proto!(a["spawn"])
        raise ValidationError, "an NPC is made in a room" if p.kind == "npc" && a["into"].to_s == "actor"

        into!(ctx, a)
        world.spawn_allowed!(p.id) if world.respond_to?(:spawn_allowed!)
      end

      def into!(ctx, a) = a["into"].to_s == "actor" ? who!(ctx, { "who" => "actor" }) : room!(ctx, a["into"])

      def do_spawn(ctx, a)
        tag = "logic:#{ctx.source}/#{a['spawn']}"
        into = into!(ctx, a)
        eco.after_commit { world.spawn(a["spawn"], into: into, spawned_by: tag) if world.spawned_count(tag) < (a["limit"] || 1).to_i }
      end

      def check_destroy(ctx, a)
        e = ctx.role(a["destroy"]) or raise ValidationError, "there is no #{a['destroy']}"
        raise ValidationError, "a player's character, a room or a way is not destroyed" unless e.is_a?(Item) || e.is_a?(Mobile) || e.is_a?(Vehicle)
        return if ctx.reach.nil? || (whose = Ownership.stake(engine, e)).nil?

        # (a builder's own token may be used up in somebody's hands; nothing else of a player's)
        mine = e.is_a?(Item) && ctx.reach.area?(e.proto_id.to_s.split(":").first) && Ownership.own_claim(engine, e).nil? && !(e.respond_to?(:contents) && e.contents.any?)
        raise ValidationError, "#{e.name} is or belongs to #{whose}" unless mine
      end

      def do_destroy(ctx, a)
        e = ctx.role(a["destroy"])
        eco.after_commit { world.destroy(e) if e.world }
      end

      def check_move(ctx, a)
        room!(ctx, a["move"])
        e = who!(ctx, a)
        raise ValidationError, "it cannot be moved" unless e.is_a?(Actor)
        raise ValidationError, "not out of a fight" if engine.combat.enabled? && engine.combat.engaged?(e)
      end

      def do_move(ctx, a)
        e = who!(ctx, a)
        to = room!(ctx, a["move"])
        eco.after_commit do
          next unless e.world

          world.move_actor(e, to, silent: a["silent"] == true)
          engine.show_room(e) if e.is_a?(Character) && e.session
        end
      end

      def way!(a)
        rid, dir = a["door"].to_s.split("/", 2)
        r = world.room(rid) or raise ValidationError, "there is no room #{rid}"
        ex = r.get_exit(Directions.normalize(dir) || dir) or raise ValidationError, "there is no way #{dir} in #{rid}"
        [r, ex]
      end

      def check_door(_ctx, a) = way!(a)[1].door? || raise(ValidationError, "#{a['door']} has no door")

      def do_door(_ctx, a)
        r, ex = way!(a)
        was = { "closed" => ex.closed?, "locked" => ex.flag?("locked") }
        undo do
          [ex, world.reverse_exit(r, ex)].compact.select(&:door?).each { |s| was.each { |f, on| on ? s.set_flag(f) : s.clear_flag(f) } }
          world.exit_changed(r, ex)
        end
        engine.interactions.door(r, ex, a["do"])
      end

      def mech!(ctx, a)
        r = room!(ctx, a["room"])
        r.items.find { |i| i.proto_id == a["mechanism"] } or raise ValidationError, "there is no #{proto!(a['mechanism']).name} in #{r.name}"
      end

      def check_mechanism(ctx, a)
        m = mech!(ctx, a)
        sp = engine.interactions.mech_spec(m) or raise ValidationError, "#{m.name} is no mechanism"
        raise ValidationError, "#{m.name} has no state #{a['state']}" unless sp["states"].include?(a["state"].to_s)
      end

      def do_mechanism(ctx, a)
        m = mech!(ctx, a)
        was = engine.interactions.state_of(m)
        undo { engine.interactions.write_state(m, engine.interactions.mech_state(m).merge("state" => was)) }
        engine.interactions.set_state(m, a["state"].to_s, actor: ctx.actor.is_a?(Actor) ? ctx.actor : nil)
      end

      def do_signal(ctx, a) = engine.interactions.send_signal(a["signal"], a["value"].to_s, actor: ctx.actor.is_a?(Actor) ? ctx.actor : nil)

      def check_condition(ctx, a) = engine.environment.check_scope!(scope(ctx, a["scope"]))

      def do_condition(ctx, a)
        sc = scope(ctx, a["scope"])
        restore_condition(sc, a["condition"])
        engine.environment.set_condition(sc, a["condition"], a.fetch("value", true), seconds: a["seconds"])
      end

      def do_clear_condition(ctx, a)
        sc = scope(ctx, a["scope"])
        restore_condition(sc, a["clear_condition"])
        engine.environment.clear_condition(sc, a["clear_condition"])
      end

      def restore_condition(sc, name)
        was = engine.environment.condition_entry(sc, name)
        undo do
          was ? engine.environment.set_condition(sc, name, was["value"], seconds: was["until"] && [was["until"] - Time.now.to_f, 0.1].max) : engine.environment.clear_condition(sc, name)
        end
      end

      def check_weather(_ctx, a) = engine.environment.check_scope!(a["scope"] || raise(ValidationError, "weather needs a scope (zone:x or area:x)"))
      def do_weather(_ctx, a) = eco.after_commit { engine.environment.set_weather(a["scope"], a["weather"]) }

      # -- people
      def resource!(e, id)
        raise ValidationError, "resources are not enabled" unless rpg.resources?

        d = rpg.defs.resource(id) || rpg.defs.find_resource(id) or raise ValidationError, "there is no resource #{id}"
        raise ValidationError, "#{e.name} has no #{d.name}" unless rpg.block(e)&.has_resource?(d.id)

        d.id
      end

      def check_resource(ctx, a)
        raise ValidationError, "resource: add or set" unless a["add"] || a["set"]

        e = who!(ctx, a)
        id = resource!(e, a["resource"])
        raise ValidationError, "not enough #{rpg.defs.resource(id).name.downcase}" if a["add"].to_f.negative? && rpg.resource_value(e, id).to_f < -a["add"].to_f
      end

      def do_resource(ctx, a)
        e = who!(ctx, a)
        id = resource!(e, a["resource"])
        was = rpg.resource_value(e, id)
        undo { rpg.set_resource(e, id, was, reason: :script) }
        if a["set"] then rpg.set_resource(e, id, a["set"].to_f, reason: :script)
        elsif a["add"].to_f.negative? then rpg.consume(e, id, -a["add"].to_f, reason: :script)
        else rpg.restore(e, id, a["add"].to_f, reason: :script)
        end
      end

      def vital!(e)
        raise ValidationError, "combat is not enabled" unless engine.combat.enabled?

        resource!(e, engine.combat.vital_id(e))
      end

      def check_heal(ctx, a) = vital!(who!(ctx, a))
      def check_hurt(ctx, a) = vital!(who!(ctx, a))

      def do_heal(ctx, a)
        e = who!(ctx, a)
        was = rpg.resource_value(e, vital!(e))
        undo { rpg.set_resource(e, vital!(e), was, reason: :script) }
        rpg.restore(e, vital!(e), a["heal"].to_f, reason: :script)
      end

      def do_hurt(ctx, a)
        e = who!(ctx, a)
        return unless e.world && !engine.combat.safe_room?(e.room)

        rpg.consume(e, vital!(e), a["hurt"].to_f, partial: true, reason: :script)
        e.send_text(ctx.text(a["text"], viewer: e)) if a["text"] && e.respond_to?(:send_text)
        engine.combat.check_defeat(e, by: nil, act: nil)
      end

      def check_state(ctx, a)
        who!(ctx, a)
        raise ValidationError, "there is no combat state #{a['state'] || a['clear_state']}" unless engine.combat.enabled? && engine.combat.defs.state((a["state"] || a["clear_state"]).to_s)
      end
      alias check_clear_state check_state

      def do_state(ctx, a)
        e = who!(ctx, a)
        had = engine.combat.has_state?(e, a["state"])
        undo { engine.combat.clear_state(e, a["state"]) } unless had
        engine.combat.set_state(e, a["state"], source: "logic:#{ctx.source}"[0, 60], duration: a["seconds"])
      end

      def do_clear_state(ctx, a)
        e = who!(ctx, a)
        eco.after_commit { engine.combat.clear_state(e, a["clear_state"]) if e.world }
      end

      MODIFIER = %w[stat op value stack].freeze
      def check_modifier(ctx, a)
        who!(ctx, a)
        raise ValidationError, "statistics are not enabled" unless rpg.enabled?

        m = a["modifier"].transform_keys(&:to_s)
        bad = m.keys - MODIFIER
        raise ValidationError, "modifier: unknown #{bad.join(', ')} (known: #{MODIFIER.join(', ')})" unless bad.empty?
        raise ValidationError, "there is no statistic #{m['stat']}" unless rpg.defs.find(m["stat"].to_s)
      end

      def do_modifier(ctx, a)
        e = who!(ctx, a)
        m = a["modifier"].transform_keys(&:to_s)
        src = "logic:#{ctx.source}"
        undo { rpg.remove_modifiers(e, source: src) }
        rpg.apply_modifier(e, stat: rpg.defs.find(m["stat"].to_s).id, op: (m["op"] || "add").to_s, value: m["value"].to_f, source: src,
                              duration: (a["seconds"] || 60).to_f, reason: :script)
      end

      def do_clear_modifier(ctx, a)
        e = who!(ctx, a)
        src = a["clear_modifier"].to_s
        src = "logic:#{src}" unless src.start_with?("logic:")
        eco.after_commit { rpg.remove_modifiers(e, source: src) if e.world }
      end

      def check_perform(ctx, a)
        who!(ctx, a, "subject")
        raise ValidationError, "there is no ability #{a['perform']}" unless engine.combat.enabled? && engine.combat.defs.find(:action, a["perform"].to_s)
      end

      def do_perform(ctx, a)
        e = who!(ctx, a, "subject")
        d = engine.combat.defs.find(:action, a["perform"].to_s)
        on = a["on"] ? ctx.role(a["on"]) : nil
        engine.combat.engage(e, on) if on && d["kind"] == "attack" && !engine.combat.engaged?(e)
        engine.combat.act(e, d, target: on, by: :ai)
      end

      def check_flag(ctx, a)
        who!(ctx, a)
        raise ValidationError, "a flag's name is small letters, digits and _" unless Attributes::ID.match?((a["flag"] || a["clear_flag"]).to_s)
      end
      alias check_clear_flag check_flag

      def do_flag(ctx, a) = flag(who!(ctx, a), a["flag"], true)
      def do_clear_flag(ctx, a) = flag(who!(ctx, a), a["clear_flag"], false)

      def flag(e, name, on)
        was = e.flag?(name)
        undo { was ? e.set_flag(name) : e.clear_flag(name) }
        on ? e.set_flag(name) : e.clear_flag(name)
        world.mark_dirty(e)
      end

      # Values under names of the builder's own: none of the engine's.
      def check_set(ctx, a)
        e = who!(ctx, a)
        a["set"].each do |k, v|
          raise ValidationError, "set: #{k} is small letters, digits and _" unless k.to_s.match?(/\A[a-z][a-z0-9_]{0,31}\z/)
          raise ValidationError, "set: #{k} belongs to the engine" if RESERVED.include?(k.to_s) || e[k].is_a?(Hash) || e[k].is_a?(Array)
          raise ValidationError, "set: #{k} is a number, a short text, true or false" unless v.is_a?(Numeric) || v == true || v == false || v.nil? || (v.is_a?(String) && v.size <= 200)
        end
      end
      # (what the engine and its packs keep there as plain values; what they
      # keep as lists and objects is theirs in any case)
      RESERVED = %w[account appearance autotech behavior_errors bond combat combat_behavior companion contractor craft disabled_behaviors disabled_slots environment extra_slots faction_rank gear
                    geography layout logic map_data mech met_guide mount_owner name newcomer_purse owner party_loot persistence prefs protected_until rebuild
                    resources reward_ops role stat stats structure tech_aliases title titles triggers unlocks vehicle vehicle_name war_rewards].freeze

      def do_set(ctx, a)
        e = who!(ctx, a)
        a["set"].each do |k, v|
          k = k.to_s
          was = e[k]
          undo { e[k] = was }
          e[k] = v.is_a?(String) && (m = v.match(/\A([+-])(\d+(?:\.\d+)?)\z/)) ? plain_number(was.to_f + "#{m[1]}#{m[2]}".to_f) : v
        end
        world.mark_dirty(e)
      end

      def plain_number(f) = f == f.to_i ? f.to_i : f

      def do_skill_xp(ctx, a)
        e = character!(ctx, a)
        a["skill_xp"].each { |id, n| eco.after_commit { rpg.award_skill_xp(e, id.to_s, n.to_f, source: "script") } }
      end

      # -- things and money
      def count(a) = (a["count"] || 1).to_i.clamp(1, 100)

      def check_give(ctx, a)
        who!(ctx, a)
        raise ValidationError, "#{a['give']} is no item" unless proto!(a["give"]).kind == "item"
      end

      def do_give(ctx, a)
        e = who!(ctx, a)
        n = count(a)
        eco.after_commit { n.times { world.spawn(a["give"], into: e, spawned_by: "logic:#{ctx.source}") } }
      end

      def check_take(ctx, a)
        e = who!(ctx, a)
        raise ValidationError, "#{proto!(a['take']).name} is missing" if Checks.carried(engine, e, a["take"]) < count(a)
      end

      def do_take(ctx, a)
        e = who!(ctx, a)
        to = a["to"] ? ctx.role(a["to"]) : nil
        # Things go only once everything has worked out; until then they are
        # spoken for, so that two actions don't take the same one.
        n = count(a)
        key = [e.id, a["take"].to_s]
        ctx.spoken[key] = ctx.spoken[key].to_i + n
        raise ValidationError, "#{proto!(a['take']).name} is missing" if Checks.carried(engine, e, a["take"]) < ctx.spoken[key]

        eco.after_commit { engine.gameplay.quests.take_items(e, a["take"], n, to.is_a?(Actor) ? to : nil) }
      end

      def check_money(ctx, a)
        e = who!(ctx, a)
        a["money"].each do |cur, n|
          raise ValidationError, "money: whole numbers" unless n.is_a?(Integer)
          raise ValidationError, "#{e.name} cannot pay #{eco.fmt(cur.to_s, -n)}" if n.negative? && e.balance(cur.to_s) < -n
        end
      end

      def do_money(ctx, a)
        e = who!(ctx, a)
        a["money"].each do |cur, n|
          if n.positive? then eco.issue(to: e, cur: cur.to_s, amount: n, source: "logic", meta: { "by" => ctx.source })
          elsif n.negative? then eco.destroy(from: e, cur: cur.to_s, amount: -n, sink: "logic", meta: { "by" => ctx.source })
          end
        end
      end

      def check_reputation(ctx, a)
        character!(ctx, a)
        raise ValidationError, "reputation: whole numbers" unless a["reputation"].values.all?(Integer)
      end

      def do_reputation(ctx, a)
        e = character!(ctx, a)
        a["reputation"].each do |f, n|
          was = e.standing(f.to_s)
          undo { e.adjust_reputation(f.to_s, was - e.standing(f.to_s)) }
          engine.api.adjust_standing(e, f.to_s, n, reason: :logic)
        end
      end

      # -- quests and talk
      def quest!(id) = engine.gameplay&.quests&.get(id.to_s) || raise(ValidationError, "there is no quest #{id}")

      def check_quest(ctx, a)
        e = character!(ctx, {})
        q = quest!(a["quest"])
        why = (a["do"] || "accept") == "accept" && engine.gameplay.quests.refusal(e, q)
        raise ValidationError, why if why
      end

      def do_quest(ctx, a)
        qs = engine.gameplay.quests
        q = quest!(a["quest"])
        e = ctx.actor
        giver = ctx.subject.is_a?(Mobile) ? ctx.subject : nil
        case a["do"] || "accept"
        when "accept" then qs.accept(e, q, giver: giver)
        when "complete" then qs.complete(e, q, giver: giver)
        when "abandon" then qs.abandon(e, q)
        else raise ValidationError, "quest: do is accept, complete or abandon"
        end
      end

      def check_progress(ctx, a)
        character!(ctx, {})
        raise ValidationError, "progress: visit:<room> or talk:<npc>" unless a["progress"].to_s.match?(/\A(visit|talk):[a-z0-9_]+:[a-z0-9_]+\z/)
      end

      def do_progress(ctx, a)
        kind, ref = a["progress"].split(":", 2)
        e = ctx.actor
        eco.after_commit { engine.gameplay.quests.note(e, kind, ref) }
      end

      def check_dialogue(ctx, a)
        character!(ctx, {})
        npc = ctx.role(a["dialogue"])
        raise ValidationError, "it has no dialogue" unless npc.is_a?(Mobile) && engine.gameplay&.dialogue&.dialogue_for(npc)
      end

      def do_dialogue(ctx, a)
        c = ctx.actor
        s = c.session
        return unless s && s.handler.is_a?(Session::Handlers::Playing) # (not in the middle of something else)

        lines, conv = engine.gameplay.dialogue.start(c, ctx.role(a["dialogue"]))
        c.send_text(Array(lines).join("\n"))
        s.push_handler(Session::Handlers::Conversation.new(conv)) if conv
      end

      # -- this system
      def check_timer(ctx, a)
        d = @system.timers.definition!(a["timer"], near: ctx.near)
        # (others' timers may be started, as their makers meant them to be, and not stopped)
        raise ValidationError, "the timer #{d.key} is not #{ctx.reach.what} #{ctx.reach}'s own" if ctx.reach && d["owner"] != "entity" && !%w[start].include?((a["do"] || "start").to_s) && !ctx.reach.own?(d)
      end

      def do_timer(ctx, a)
        owner = a["for"] ? ctx.role(a["for"]) : nil
        @system.timers.command(a["timer"], (a["do"] || "start").to_s, owner: owner, near: ctx.near, seconds: a["seconds"], actor: ctx.actor)
      end

      def check_trigger(ctx, a)
        t = @system.trigger(a["trigger"], near: ctx.near) || raise(ValidationError, "there is no trigger #{a['trigger']}")
        raise ValidationError, "the trigger #{t.key} is not #{ctx.reach.what} #{ctx.reach}'s own" if ctx.reach && !ctx.reach.own?(t)
      end
      def do_trigger(ctx, a)
        t = @system.trigger(a["trigger"], near: ctx.near)
        eco.after_commit { @system.switch!(t, a["do"].to_s != "disable") }
      end

      def check_event(_ctx, a)
        raise ValidationError, "event: a name of small letters, digits and _" unless a["event"].to_s.match?(/\A[a-z][a-z0-9_]{0,47}\z/)
      end

      def do_event(ctx, a)
        data = (a["data"].is_a?(Hash) ? a["data"] : {}).to_h { |k, v| [k.to_s, v.is_a?(String) ? ctx.text(v) : v] }
        @system.publish_custom(a["event"], ctx, data)
      end

      # -- what happens next
      def check_cancel(ctx, _a)
        raise ValidationError, "cancel: only before something happens" unless ctx.event.nil? || @system.before?(ctx.event)
      end

      def do_cancel(ctx, a)
        ctx.event&.cancel!(ANSI.strip(ctx.text(a["cancel"])))
        ctx.stopped = true
      end

      def do_stop(ctx, a) = (ctx.stopped = true if a["stop"])
    end

    # How much one thing that happens may set off: actions, and triggers
    # inside triggers, all together.
    class Budget
      class Spent < ValidationError; end

      attr_reader :used

      def initialize(max) = (@max = max) && (@used = 0)

      def spend!(n = 1)
        @used += n
        raise Spent, "more than #{@max} actions from one event" if @used > @max
      end
    end
  end
end
