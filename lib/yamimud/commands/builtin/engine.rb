# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # `engine`: what the server is made of and whether that is as it should
      # be (Diagnostics::System). `metrics`, `storage`, `integrity`, `users`
      # and `gmcp` stay as they are; this leads to what they have no room for.
      module EngineCommand
        PAGES = %w[health memory objects timers events storage network snapshot compare diagnostics].freeze
        MARK = { "good" => "{green}good {x}", "watch" => "{yellow}watch{x}", "bad" => "{red}bad  {x}" }.freeze

        module_function

        def register(r)
          r.register("engine", capability: "admin", category: "admin", abbrev: false, usage: "engine [#{PAGES.join(' | ')}]",
                               help: "The state of the server. 'engine' or 'engine health' sums it up. The other pages go into detail: memory, objects, timers, events and who hears them, storage and each connection. " \
                                     "'engine snapshot' keeps all numbers and 'engine compare' shows what has changed since. 'engine diagnostics' looks for things that should not be there.") do |ctx|
            page(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
        end

        def page(ctx)
          d = ctx.engine.diagnostics
          case (word = ctx.arg(0).to_s.downcase)
          when "", "health" then ctx.reply("{bwhite}Engine{x} (YamiMUD #{VERSION}, up #{Views.duration(Time.now - ctx.engine.started_at)})\n" + d.health.map { |n, s, t| "  #{MARK[s]}  #{n.ljust(20)} #{ANSI.escape(t)}" }.join("\n"))
          when "memory" then ctx.reply(memory(ctx, d))
          when "objects" then ctx.reply(objects(ctx, d))
          when "timers" then ctx.reply(timers(ctx, d))
          when "events" then events(ctx, d)
          when "storage" then ctx.reply("{bwhite}Storage{x}\n" + pairs(d.storage) + "\n'storage' has the durability settings.")
          when "network" then network(ctx, d)
          when "snapshot" then ctx.reply("Kept as #{d.snapshot!(ctx.arg(1))}. 'engine compare#{" #{ctx.arg(1)}" if ctx.arg(1)}' shows what has changed since. (#{d.snapshots.size} of #{Diagnostics::System::SNAPSHOTS}; a restart forgets them.)")
          when "compare" then ctx.reply(compare(ctx, d))
          when "diagnostics" then diagnostics(ctx, d)
          else ctx.fail!("engine #{word}? There is: #{PAGES.join(', ')}.")
          end
        end

        def pairs(h, pad = 20)
          h.map do |k, v|
            text = case v
                   when Hash then v.map { |a, b| "#{a} #{b}" }.join(", ")
                   when Array then v.join(", ")
                   else v.to_s
                   end
            "  #{k.to_s.tr('_', ' ').ljust(pad)} #{ANSI.escape(text.empty? ? '-' : text)}"
          end.join("\n")
        end

        def memory(_ctx, d)
          m = d.memory
          lines = ["{bwhite}Memory{x}", "  the process           #{m['rss_mb']} MB#{m['growth_mb_h'] ? ", #{format('%+.1f', m['growth_mb_h'])} MB an hour (last #{Views.duration(m['samples'] * Diagnostics::System::EVERY)})" : ''}",
                   "  Ruby's heap           #{m['live_objects']} objects, #{m['heap_use']}% of #{m['heap_pages']} pages in use, #{m['old_objects']} of them old",
                   "  garbage collection    #{m['gc_runs']} runs (#{m['gc_major']} complete)#{", #{m['gc_ms']} ms altogether" if m['gc_ms']}"]
          lines << "{bwhite}The longest lists{x}"
          lines += d.stores(15).map { |n, c| "  #{n.ljust(32)} #{c}" }
          lines << "'engine diagnostics deep' looks for what is still held of players and things that are gone."
          lines.join("\n")
        end

        def objects(_ctx, d) = "{bwhite}What there is{x}\n#{pairs(d.objects)}"

        def timers(ctx, d)
          t = d.timers
          rows = t["groups"].first(25).map { |g| [g["name"].empty? ? "-" : g["name"], g["tasks"], g["repeating"], Views.duration([g["next"], 0].max)] }
          ["{bwhite}Timers{x}: #{t['tasks']} tasks wait, #{t['repeating']} of them come again; #{t['lasting']} lasting timer(s) ('timer').", Views.table(rows, %w[task waiting repeating next\ in], viewer: ctx.actor),
           t["orphans"].empty? ? nil : "{yellow}Of something that is gone:{x} #{ANSI.escape(t['orphans'].first(20).join(', '))}"].compact.join("\n")
        end

        # -- events ---------------------------------------------------------------------------------------

        def events(ctx, d)
          pr = d.probe
          word = ctx.arg(1).to_s.downcase
          case word
          when ""
            e = d.events
            lines = ["{bwhite}Events{x}: #{e['handlers']} handlers for #{e['events']} events. #{e['errors']} error(s) and #{e['stopped']} circle(s) stopped since the start.",
                     pairs(e["owners"].first(25).to_h { |k, v| [k, v] })]
            lines << "{yellow}Switched off after failures:{x}\n" + e["disabled"].each_with_index.map { |x, i| "  #{i + 1}. #{x['event']} (#{x['owner']}): #{ANSI.escape(x['error'])}" }.join("\n") unless e["disabled"].empty?
            lines << "{yellow}Of packs or people that are gone:{x} #{e['obsolete'].first(10).join(', ')}" unless e["obsolete"].empty?
            lines << "'engine events <event>' lists who hears one; 'measure [minutes]' and 'top' time them; 'trace <event | here | thing | all>', 'log' and 'stop' follow them; 'enable <number>' switches one on again."
            ctx.reply(lines.join("\n"))
          when "measure"
            pr.measure!(ctx.arg(1 + 1) || Diagnostics::Probe::MINUTES)
            ctx.reply("Measuring for #{Views.duration(pr.seconds_left)}. 'engine events top' shows the result.")
          when "top" then ctx.reply(top(ctx, pr))
          when "trace" then trace(ctx, pr)
          when "log"
            rows = pr.rows.last(40)
            ctx.reply(rows.empty? ? "Nothing was traced." : rows.map { |r| "  #{Time.at(r.at).strftime('%H:%M:%S')} #{ANSI.escape(pr.line(r))}" }.join("\n"))
          when "stop" then ctx.reply(pr.stop! ? "Stopped." : "Nothing is measured or traced.")
          when "enable"
            entry = ctx.arg(2).to_i.positive? ? ctx.engine.events.disabled[ctx.arg(2).to_i - 1] : nil
            ctx.fail!("Which one? 'engine events' has the numbers.") unless entry
            ctx.engine.events.enable!(entry)
            Log.audit("DIAGNOSTICS #{ctx.actor.name} switches the handler of #{entry[:owner]} for #{entry[:event]} on again")
            ctx.reply("The handler of #{pr.owner_name(entry[:owner])} for #{entry[:event]} is on again.")
          else
            list = d.handlers(word)
            return ctx.reply("Nobody hears #{word}.") if list.empty?

            rows = list.map { |h| [h["priority"], h["owner"], h["failures"], h["runs"] || "-", h["mean"] ? format("%.3f", h["mean"]) : "-", h["from"] || "-"] }
            ctx.reply("Who hears #{word}, in the order they are asked:\n" + Views.table(rows, %w[priority owner failures runs ms from], viewer: ctx.actor))
          end
        end

        def top(ctx, pr)
          rows = pr.top(20)
          return "Nothing was measured. 'engine events measure' begins." if rows.empty?

          "The handlers that took longest#{", so far (#{Views.duration(pr.seconds_left)} left)" if pr.measuring?}:\n" +
            Views.table(rows.map { |r| [r["event"], r["owner"], r["runs"], format("%.1f", r["ms"]), format("%.3f", r["mean"]), format("%.1f", r["max"]), r["cancelled"]] }, %w[event owner runs ms each most refused], viewer: ctx.actor) +
            "\nThe events that came most often:\n" +
            Views.table(pr.events(10).map { |r| [r["event"], r["runs"], format("%.1f", r["ms"]), r["cancelled"]] }, %w[event times ms refused], viewer: ctx.actor)
        end

        def trace(ctx, pr)
          name = ctx.rest(2).strip
          ctx.fail!("engine events trace <event | here | thing | all>") if name.empty?
          what = if name == "all" then {}
                 elsif name == "here" then { "thing" => ctx.room.id }
                 elsif ctx.engine.events.subscribed?(name) || name.match?(/\A[a-z]+_[a-z_]+\z/) then { "event" => name }
                 else
                   e = ctx.find_target(name) || ctx.world.character(name) || ctx.fail!("There is no event or thing called #{name}.")
                   { "thing" => e.is_a?(Character) ? e.name : e.id }
                 end
          Log.audit("DIAGNOSTICS #{ctx.actor.name} traces events #{what}")
          pr.trace!(what, session: ctx.session)
          ctx.reply("Tracing #{what.empty? ? 'every event' : what.values.first} for #{Views.duration(pr.seconds_left)}. 'engine events stop' ends it.")
        end

        # -- network --------------------------------------------------------------------------------------

        def network(ctx, d)
          n = d.network
          word = ctx.arg(1).to_s
          case word.downcase
          when ""
            rows = n.list(ctx.session).first(40).map { |r| r.values_at("id", "who", "client", "transport", "waiting", "queued", "dropped", "full", "faults") }
            ctx.reply("{bwhite}Network{x}\n#{pairs(n.totals)}\n" + Views.table(rows, %w[id who client by waiting lines dropped slow faults], viewer: ctx.actor) +
                      "\n'engine network <player | id>' for one; 'engine network trace <player | id | new>' follows one.")
          when "trace"
            who = ctx.arg(2) or ctx.fail!("engine network trace <player | id | new>")
            n.trace!(ctx.session, who.casecmp?("new") ? :new : Admin.gmcp_session(ctx, who))
            ctx.reply("Following #{who.casecmp?('new') ? 'every connection from now on' : who.capitalize} for up to #{GmcpWatch::MINUTES} minutes or #{GmcpWatch::MAX_MESSAGES} lines: what is agreed on, GMCP, and how much comes and goes, never what is written. 'engine network stop' ends it.")
          when "stop" then ctx.reply(ctx.engine.gmcp_watch.stop(ctx.session) ? "You no longer follow anybody." : "You follow nobody.")
          else
            s = Admin.gmcp_session(ctx, word)
            ctx.fail!("You may not look at them.") unless n.may_see?(ctx.session, s)
            h = n.one(s)
            numbers = h.delete("numbers")
            h["connected"] = "#{Views.duration(Time.now.to_i - h['connected'])} ago"
            h["idle"] = Views.duration(h["idle"])
            ctx.reply("{bwhite}Connection #{s.id}{x}\n#{pairs(h)}\n{bwhite}What came and went{x}\n#{pairs(numbers)}")
          end
        end

        # -- comparing and looking for trouble ------------------------------------------------------------

        def compare(ctx, d)
          c = d.compare(ctx.arg(1), ctx.arg(2))
          return "Nothing has changed since #{c['from']}." if c["rows"].empty?

          "From #{c['from']} to #{c['to']} (#{Views.duration(c['seconds'])}):\n" +
            Views.table(c["rows"].first(40).map { |n, a, b, x| [n, a, b, format(x == x.to_i ? "%+d" : "%+.1f", x)] }, %w[what was is difference], viewer: ctx.actor) + ("\n#{c['rows'].size - 40} more." if c["rows"].size > 40).to_s
        end

        def diagnostics(ctx, d)
          deep = ctx.arg(1).to_s.casecmp?("deep")
          list = d.findings(deep: deep, by: ctx.actor.name)
          more = deep ? "" : "\n'engine diagnostics deep' looks at every object in memory as well. It stops the game for a moment."
          return ctx.reply("Nothing that should not be there was found.#{more}") if list.empty?

          marks = { "error" => "{red}error  {x}", "warning" => "{yellow}warning{x}", "note" => "{dim}note   {x}" }
          ctx.reply("{bwhite}What was found{x}\n" + list.sort_by { |s, _| marks.keys.index(s) }.first(60).map { |s, t| "  #{marks[s]} #{ANSI.escape(t)}" }.join("\n") + more)
        end
      end
    end
  end
end
