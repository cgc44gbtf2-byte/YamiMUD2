# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Rules, triggers, scripts of actions and lasting timers, for staff
      # (docs/LOGIC.md). They are written as records (recedit, the Studio) or
      # in content packs; here they are looked at, tried, followed and switched.
      module Logic
        L = YamiMUD::Logic
        BIG = 60 # rows of one list

        module_function

        def register(r)
          opts = { capability: "build", category: "building", abbrev: false }
          r.register("trigger", **opts, aliases: %w[triggers], usage: "trigger [list [words] | show | at [thing] | why | test | log | trace | enable | disable | hang | unhang | reset | events | actions | conditions]",
                                        help: "Triggers: what happens when something happens. Lists them, shows one, says which are here and why one does not run, and switches them on and off. " \
                                              "They are written with 'recedit trigger <id> create' or in the Studio.") { |ctx| safely(ctx) { trigger(ctx) } }
          r.register("timer", **opts, aliases: %w[timers], usage: "timer [list | show | start | stop | restart | suspend | resume | clean] [name]",
                                      help: "Lasting timers: the ones that run and when they are due. They go on after a restart. Starts, stops, suspends and resumes them.") { |ctx| safely(ctx) { timer(ctx) } }
          r.register("rule", **opts, usage: "rule [list | show <name> | test <name> [player or thing]]",
                                     help: "Rules: conditions with a name, used by triggers, ways, shops, quests and the like. 'rule test' shows each part and whether it holds.") { |ctx| safely(ctx) { rule(ctx) } }
          r.register("script", **opts, aliases: %w[scripts], usage: "script [list | show <name> | test <name> [target] | run <name> [target]]",
                                       help: "Scripts of actions that triggers and timers use. 'script test' says what one would do; 'script run' does it.") { |ctx| safely(ctx) { script(ctx) } }
        end

        def safely(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def sys(ctx) = ctx.engine.logic

        # -- triggers -------------------------------------------------------------------------------------

        def trigger(ctx)
          s = sys(ctx)
          case (word = ctx.arg(0).to_s.downcase)
          when "", "list" then ctx.reply(trigger_list(ctx, s, ctx.rest(1)))
          when "show" then ctx.reply(show(ctx, s, "trigger", ctx.arg(1)))
          when "at", "here" then ctx.reply(at(ctx, s, word == "here" ? "" : ctx.rest(1)))
          when "why" then ctx.reply(why(ctx, s, ctx.arg(1), ctx.arg(2)))
          when "test" then ctx.reply(test(ctx, s, "trigger", ctx.arg(1), ctx.rest(2)))
          when "log" then ctx.reply(log(ctx, s, ctx.arg(1)))
          when "trace" then trace(ctx, s)
          when "enable", "disable" then switch(ctx, s, word == "enable")
          when "hang", "unhang" then hang(ctx, s, word)
          when "reset" then reset(ctx, s)
          when "events" then ctx.reply(events)
          when "actions" then ctx.reply(actions(s))
          when "conditions" then ctx.reply(conditions(ctx))
          else ctx.reply(show(ctx, s, "trigger", word))
          end
        end

        def trigger_list(ctx, s, words)
          words = words.downcase.split
          list = s.defs.all("trigger").values.select { |t| words.all? { |w| [t.key, t.origin, t["on"], *Array(t["attach"])].any? { |x| x.to_s.downcase.include?(w) } } }
          return none(s, "There are no triggers#{words.empty? ? '. Write one with: recedit trigger <id> create' : ' like that.'}") if list.empty?

          rows = list.sort_by(&:key).first(BIG).map do |t|
            c = s.tracer.count(t.key)
            [t.key, t["on"], Array(t["attach"]).first(2).join(", ") + (Array(t["attach"]).size > 2 ? "..." : ""), state(s, t), c&.runs || 0, c&.errors || 0]
          end
          [Views.table(rows, %w[trigger on at state ran failed], viewer: ctx.actor), ("#{list.size - BIG} more: 'trigger list <words>'." if list.size > BIG), problems(s)].compact.join("\n")
        end

        def state(s, t)
          return "off (staff)" if s.off?(t.key)

          t.on? ? "on" : "off"
        end

        # (one that is not finished, or not in order, is in no list: say so)
        def none(s, text) = [text, problems(s)].compact.join("\n")

        def problems(s)
          s.defs.problems.empty? ? nil : "{yellow}Problems:{x}\n" + s.defs.problems.first(10).map { |p| "  #{ANSI.escape(p)}" }.join("\n")
        end

        def find(ctx, s, type, name)
          ctx.usage! if name.to_s.empty?
          s.defs.get(type, name.downcase, near: ctx.room&.area&.key) || ctx.fail!("There is no #{type.tr('_', ' ')} called #{name}.")
        end

        def show(ctx, s, type, name)
          d = find(ctx, s, type, name)
          h = d.to_h.reject { |k, _| %w[key id origin].include?(k) }
          lines = ["{bwhite}#{type.tr('_', ' ').capitalize} #{d.key}{x} (#{d.origin})"]
          h.each do |k, v|
            text = v.is_a?(Hash) || v.is_a?(Array) ? JSON.generate(v) : v.to_s
            lines << "  #{k.ljust(14)} #{ANSI.escape(text)}"
          end
          lines << "  it asks for    #{ANSI.escape(Gear::Conditions.describe(d['when']))}" if d["when"]
          lines << "  place          none: things name it themselves ('trigger hang <thing> #{d.key}')" if type == "trigger" && Array(d["attach"]).empty?
          if type == "trigger"
            lines << "  state          #{state(s, d)}#{off_why(s, d)}"
            if (c = s.tracer.count(d.key))
              lines << "  since start    ran #{c.runs} of #{c.checked} times, failed #{c.errors}; #{format('%.2f', c.checked.zero? ? 0 : c.ms / c.checked)} ms on average, #{format('%.2f', c.max)} at most"
              lines << "  last           #{L::Tracer::WORDS[c.last] || c.last}, #{Views.duration([s.now - c.last_at, 0].max)} ago"
            end
          end
          lines.join("\n")
        end

        def off_why(s, d)
          o = s.state["off"][d.key] or return ""
          " #{[o['why'], o['by'] && "by #{o['by']}"].compact.join(', ')}"
        end

        # What is here: the room, its ways and a thing.
        def at(ctx, s, words)
          target = words.strip.empty? || words.strip == "here" ? ctx.room : ctx.find_target(words) || ctx.fail!("You don't see that here.")
          list = s.at(target)
          name = target.is_a?(Room) ? target.id : target.name
          return "There are no triggers at #{name}." if list.empty?

          "Triggers at #{name}:\n" + Views.table(list.map { |t, place| [t.key, t["on"], place, state(s, t)] }, %w[trigger on through state], viewer: ctx.actor)
        end

        # Who a condition is asked about: themselves, something here; another
        # player only for administrators (the answer tells what they have).
        def whom(ctx, words)
          w = words.to_s.strip
          return ctx.actor if w.empty? || w == "me"

          e = ctx.find_target(w) || (ctx.world.character(w) if ctx.can?("admin")) || ctx.fail!("You don't see that here.")
          ctx.fail!("Only admins may ask about other players.") if e.is_a?(Character) && !e.equal?(ctx.actor) && !ctx.can?("admin")
          e
        end

        def why(ctx, s, name, who)
          t = find(ctx, s, "trigger", name)
          e = whom(ctx, who)
          return "#{t.key} has no condition: it runs whenever '#{t['on']}' happens there." unless t["when"]

          run = L::Context.new(ctx.engine, source: "trigger #{t.key}", actor: e, subject: e, room: e.room, near: t.area, dry: true)
          rows = run.asking { Gear::Conditions.explain(ctx.engine, e, t["when"], room: e.room) }
          "For #{e.name}, #{t.key} asks (what an event itself says cannot be known now):\n#{tree(rows)}"
        end

        def tree(rows, depth = 0)
          rows.flat_map do |r|
            line = "#{'  ' * (depth + 1)}#{r['met'] ? '{green}[yes]{x}' : '{red}[no] {x}'} #{ANSI.escape(r['text'])}#{" {dim}(#{ANSI.escape(r['why'])}){x}" if r['why']}"
            [line] + (r["parts"] ? [tree(r["parts"], depth + 1)] : [])
          end.join("\n")
        end

        # What it would do now, without doing it.
        def test(ctx, s, type, name, words)
          d = find(ctx, s, type, name)
          target = words.strip.empty? ? nil : whom(ctx, words)
          subject = target || (type == "trigger" && %w[enter leave before_move].include?(d["on"]) ? ctx.actor : ctx.room)
          run = L::Context.new(ctx.engine, source: "test of #{d.key}", actor: ctx.actor, subject: subject, target: target, item: target.is_a?(Item) ? target : nil, room: ctx.room, near: d.area, reach: d.reach,
                                           budget: L::Budget.new(s.limit("max_actions", L::System::BUDGET).to_i), dry: true)
          run.trace = {}
          ok, reason = d["when"].nil? ? [true, nil] : run.check(d["when"])
          list = ok ? d["do"] : d["else"]
          lines = s.actions.preview(run, list || [])
          head = ok ? "#{d.key} would run for you now" : "#{d.key} would not run for you now: #{ANSI.escape(reason.to_s)}"
          head += lines.empty? ? "." : (ok ? ":" : ". Instead it would:")
          head += "\n  (and code of the pack #{d.pack}, which is not tried)" if ok && d.block
          ([head] + lines.map { |l| "  #{ANSI.escape(l)}" }).join("\n")
        rescue ValidationError => e
          "#{d.key} would be taken back: #{ANSI.escape(e.message)}"
        end

        def log(ctx, s, name)
          name = name&.downcase
          name = ctx.room.id if name == "here"
          rows = s.tracer.recent(limit: 200).select { |r| s.tracer.may_see?(ctx.session, r) }
          rows = rows.select { |r| [r.name, r.actor&.downcase, r.subject, r.room, r.result, r.event].include?(name) || r.name.split("@").first == name } if name
          rows = rows.first(25)
          return "Nothing has run#{" of #{name}" if name} lately." if rows.empty?

          "The last runs, newest first:\n" + rows.map { |r| "  #{Time.at(r.at).strftime('%H:%M:%S')} #{s.tracer.line(r)}" }.join("\n")
        end

        def trace(ctx, s)
          what, name = ctx.rest(1).downcase.split(/\s+/, 2)
          case what
          when nil
            w = s.tracer.following(ctx.session)
            return ctx.reply(w ? "You follow #{[w.what, w.name].compact.join(' ')} ('trigger trace stop')." : "You follow nothing. 'trigger trace <trigger | timer name | event name | here | <thing> | all>'.")
          when "stop", "off" then return ctx.reply(s.tracer.unfollow(ctx.session) ? "You no longer follow anything." : "You follow nothing.")
          when "all"
            ctx.require!("admin")
            kind = "all"
          when "event"
            L::Events.find(name) or ctx.fail!("There is no event #{name} ('trigger events').")
            kind = "event"
          when "timer" then (kind, name = "timer", find(ctx, s, "timer", name).key)
          when "here" then (kind, name = "thing", ctx.room.id)
          else
            if (t = s.defs.get("trigger", what, near: ctx.room&.area&.key)) then (kind, name = "trigger", t.key)
            elsif (e = ctx.find_target(ctx.rest(1)))
              ctx.require!("admin") if e.is_a?(Character) && !e.equal?(ctx.actor)
              kind = "thing"
              name = e.is_a?(Character) ? e.name : e.id
            else ctx.fail!("There is no trigger or thing called #{ctx.rest(1)} here.")
            end
          end
          s.tracer.follow(ctx.session, kind, name)
          Log.audit("LOGIC #{ctx.actor.name} follows #{kind} #{name}")
          ctx.reply("You follow #{[kind, name].compact.join(' ')} for #{L::Tracer::MINUTES} minutes or #{L::Tracer::MAX_LINES} lines. 'trigger trace stop' ends it.")
        end

        # Builders change what belongs to their areas; the rest is an administrator's.
        def may_change!(ctx, d)
          return if ctx.can?("admin")

          a = d.area && ctx.world.areas[d.area]
          ctx.fail!("#{d.key} belongs to #{d.origin}: only an administrator may do that.") unless a && ctx.world.can_build?(ctx.account, a)
        end

        def switch(ctx, s, on)
          t = find(ctx, s, "trigger", ctx.arg(1))
          may_change!(ctx, t)
          ctx.fail!("#{t.key} is #{on ? 'on' : 'off'} already.") if on != s.off?(t.key) && (on ? t.on? : true)
          ctx.fail!("#{t.key} is switched off in its definition (enabled: no): change it there.") if on && !t.on?
          s.switch!(t, on, by: ctx.actor.name)
          Log.audit("LOGIC #{ctx.actor.name} switches trigger #{t.key} #{on ? 'on' : 'off'}")
          ctx.reply("#{t.key} is #{on ? 'on' : 'off'}.")
        end

        def hang(ctx, s, word)
          m = ctx.rest(1).match(/\A(.+?)\s+([a-z0-9_:]+)\z/i) or ctx.fail!("trigger #{word} <thing | here> <trigger>")
          e = m[1].casecmp?("here") ? ctx.room : ctx.find_target(m[1]) || ctx.fail!("You don't see that here.")
          ctx.fail!("A player's character takes no triggers of its own; use a trigger at player:*.") if e.is_a?(Character)
          t = find(ctx, s, "trigger", m[2])
          room = e.is_a?(Room) ? e : e.room
          ctx.fail!("You may not build here.") unless ctx.can?("admin") || (room&.area && ctx.world.can_build?(ctx.account, room.area))
          word == "hang" ? s.hang(e, t.key) : s.unhang(e, t.key)
          Log.audit("LOGIC #{ctx.actor.name} #{word}s trigger #{t.key} #{word == 'hang' ? 'on' : 'from'} #{e.id}")
          ctx.reply(word == "hang" ? "#{e.name} has the trigger #{t.key} now." : "#{e.name} no longer has the trigger #{t.key}.")
        end

        def reset(ctx, s)
          t = find(ctx, s, "trigger", ctx.arg(1))
          may_change!(ctx, t)
          who = ctx.arg(2) && (ctx.world.character(ctx.arg(2)) || ctx.fail!("#{ctx.arg(2)} is not in the game."))
          s.forget_count!(t, who)
          Log.audit("LOGIC #{ctx.actor.name} resets trigger #{t.key}#{" for #{who.name}" if who}")
          ctx.reply("#{t.key} starts counting again#{" for #{who.name}" if who}.")
        end

        def events
          by = L::Events::DEFS.values.group_by(&:cat)
          "What triggers can wait for. Those marked ! come before it happens and can refuse it.\n" +
            by.map { |cat, l| "{bwhite}#{cat.capitalize}{x}\n" + l.map { |d| "  #{(d.name + (d.before ? ' !' : '')).ljust(23)} #{d.doc}" }.join("\n") }.join("\n")
        end

        def actions(s)
          "What triggers, timers and scripts can do:\n" + s.actions.all.values.map do |a|
            more = a.opts.empty? ? "" : " {dim}(#{a.opts.keys.join(', ')}){x}"
            "  #{a.name.ljust(16)} #{a.doc}#{more}#{' {yellow}administrators{x}' if a.level == :admin}#{" {dim}pack #{a.pack}{x}" if a.pack}"
          end.join("\n")
        end

        def conditions(ctx)
          "What conditions can ask:\n" + Gear::Conditions.keys(ctx.engine).map { |k, d| "  #{k.ljust(16)} #{d}" }.join("\n")
        end

        # -- timers ---------------------------------------------------------------------------------------

        def timer(ctx)
          s = sys(ctx)
          t = s.timers
          word = ctx.arg(0).to_s.downcase
          name = ctx.arg(1)&.downcase
          case word
          when "", "list" then ctx.reply(timer_list(ctx, s, name))
          when "show" then ctx.reply(timer_show(ctx, s, name))
          when "clean"
            ctx.require!("admin")
            n = t.clean!
            ctx.reply(n.zero? ? "There are no timers without an owner." : "#{n} timer#{'s' unless n == 1} without an owner removed.")
          when "start", "restart", "stop", "suspend", "resume"
            running = name && t[name]
            d = running ? s.defs.get("timer", running["def"]) : find(ctx, s, "timer", name)
            may_change!(ctx, d)
            if running && name.include?("@")
              ctx.fail!("Use stop, suspend or resume for one that belongs to a thing.") if word.end_with?("start")
              t.public_send(:"#{word}!", name)
            else
              t.command(d.key, word, near: d.area)
            end
            Log.audit("LOGIC #{ctx.actor.name} timer #{word} #{name}")
            v = t.view(running ? name : d.key)
            ctx.reply(v ? "#{v['name']}: #{timer_state(v)}." : "#{name} is stopped.")
          else ctx.reply(timer_show(ctx, s, word))
          end
        end

        def timer_state(v)
          case v["state"]
          when "running" then "running, due in #{Views.duration(v['remaining'])}"
          when "suspended" then "suspended with #{Views.duration(v['remaining'])} left#{" (#{v['why']})" if v['why']}"
          when "over" then "over"
          when "away" then "waiting for #{v['owner']} to come back"
          else v["state"]
          end
        end

        def timer_list(ctx, s, word)
          all = s.timers.views
          all = all.select { |v| v["name"].include?(word) || v["origin"].to_s.include?(word) } if word
          idle = s.defs.all("timer").values.reject { |d| all.any? { |v| v["timer"] == d.key } }.select { |d| word.nil? || d.key.include?(word) }
          return none(s, "There are no timers#{' like that' if word}.") if all.empty? && idle.empty?

          rows = all.first(BIG).map { |v| [v["name"], v["every"] ? Views.duration(v["every"]) : "once", timer_state(v), v["runs"], v["downtime"]] } +
                 idle.first(BIG).map { |d| [d.key, d["every"] || "once", d["owner"] == "entity" ? "for each thing; none now" : "not started", 0, d["downtime"] || "pause"] }
          [Views.table(rows, %w[timer every state runs downtime], viewer: ctx.actor), ("#{all.size - BIG} more." if all.size > BIG)].compact.join("\n")
        end

        def timer_show(ctx, s, name)
          v = name && s.timers.view(name)
          d = v ? s.defs.get("timer", v["timer"]) : find(ctx, s, "timer", name)
          text = show(ctx, s, "timer", d.key)
          return "#{text}\n  state          not started" unless v

          last = v["last"] ? ", last #{Views.duration([s.now - v['last'], 0].max)} ago" : ""
          "#{text}\n  state          #{timer_state(v)}\n  has run        #{v['runs']} times#{last}\n  belongs to     #{v['owner']}"
        end

        # -- rules and scripts ----------------------------------------------------------------------------

        def rule(ctx)
          s = sys(ctx)
          case (word = ctx.arg(0).to_s.downcase)
          when "", "list"
            list = s.defs.all("rule").values.sort_by(&:key)
            return ctx.reply(none(s, "There are no rules. Write one with: recedit rule <id> create")) if list.empty?

            ctx.reply(Views.table(list.first(BIG).map { |r| [r.key, Gear::Conditions.describe(r["when"])[0, 90], r.origin] }, %w[rule asks\ for from], viewer: ctx.actor))
          when "show" then ctx.reply(show(ctx, s, "rule", ctx.arg(1)))
          when "test"
            r = find(ctx, s, "rule", ctx.arg(1))
            e = whom(ctx, ctx.rest(2))
            rows = Gear::Conditions.explain(ctx.engine, e, { "rule" => r.key }, room: e.room)
            ctx.reply("#{r.key} #{rows.first['met'] ? 'holds' : 'does not hold'} for #{e.name}:\n#{tree(rows.first['parts'] || rows)}")
          else ctx.reply(show(ctx, s, "rule", word))
          end
        end

        def script(ctx)
          s = sys(ctx)
          case (word = ctx.arg(0).to_s.downcase)
          when "", "list"
            list = s.defs.all("action_script").values.sort_by(&:key)
            return ctx.reply(none(s, "There are no scripts. Write one with: recedit action_script <id> create")) if list.empty?

            ctx.reply(Views.table(list.first(BIG).map { |r| [r.key, Array(r["do"]).size, r["description"].to_s[0, 60], r.origin] }, %w[script actions description from], viewer: ctx.actor))
          when "show" then ctx.reply(show(ctx, s, "action_script", ctx.arg(1)))
          when "test" then ctx.reply(test(ctx, s, "action_script", ctx.arg(1), ctx.rest(2)))
          when "run"
            d = find(ctx, s, "action_script", ctx.arg(1))
            may_change!(ctx, d)
            words = ctx.rest(2)
            target = words.strip.empty? ? nil : whom(ctx, words)
            Log.audit("LOGIC #{ctx.actor.name} runs script #{d.key}#{" on #{target.id}" if target}")
            ok, run = s.run_script(d.key, actor: ctx.actor, subject: target || ctx.room, target: target, room: ctx.room)
            ctx.reply(ok ? "#{d.key} has run." : "#{d.key} was taken back: #{ANSI.escape(run.trace[:why].to_s)}")
          else ctx.reply(show(ctx, s, "action_script", word))
          end
        end
      end
    end
  end
end
