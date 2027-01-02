# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # Triggers & Timers (docs/STUDIO.md, docs/LOGIC.md).
      #
      # Definitions are records (rule, trigger, action_script, timer) of an
      # area, a zone or the whole game: they are created, changed, undone,
      # reviewed and published as every other record is. What is here besides:
      # the words they are made of, a check that says at once what is wrong, a
      # preview that does nothing, the timers that run, and what ran lately.
      module Logic
        LG = YamiMUD::Logic
        ROUTES = [
          ["GET", "/api/logic/defs", :logic_defs], ["GET", "/api/logic/words", :logic_words], ["POST", "/api/logic/check", :logic_check], ["POST", "/api/logic/preview", :logic_preview],
          ["GET", "/api/logic/timers", :logic_timers], ["POST", "/api/logic/timer", :logic_timer, true], ["GET", "/api/logic/journal", :logic_journal],
          ["POST", "/api/logic/switch", :logic_switch, true]
        ].freeze

        def logic = @engine.logic

        # What is live, and how it will be once the open drafts are published.
        def logic_defs(ctx, _p)
          ctx.require!("build")
          drafts = ws.drafts.values.select { |d| area_visible?(ctx, d.area) }
          mine = lambda do |reg, name|
            h = reg.to_h
            h["problems"] = h["problems"].select { |m| ctx.can?("admin") || (a = m[/\Aarea:([a-z0-9_]+)/, 1]).nil? || area_visible?(ctx, world.areas[a] || ws.draft(a)&.area) }
            LG::Schema::KINDS.each do |k|
              h[k] = h[k].select { |x| (a = x["origin"][/\Aarea:(.+)/, 1]).nil? || ctx.can?("admin") || area_visible?(ctx, world.areas[a] || ws.draft(a)&.area) }
              h[k].each { |x| live_state(k, x) } if name == :live
            end
            h
          end
          out = { "enabled" => logic.enabled?, "can_edit" => ctx.can?("admin"), "live" => mine.(logic.defs, :live), "areas" => working_areas(ctx).map(&:key).sort }
          if !drafts.empty? || ws.geo_draft
            out["draft"] = mine.(LG::Registry.new(@engine.content, world, geo: ws.geo_draft&.geo, areas: drafts.map(&:area)), :draft)
          end
          out
        end

        def live_state(kind, x)
          case kind
          when "trigger"
            x["off"] = logic.state["off"][x["key"]] if logic.off?(x["key"])
            c = logic.tracer.count(x["key"]) and x["count"] = c.to_h
          when "timer" then (v = logic.timers.view(x["key"])) && x["running"] = v
          end
        end

        # Everything definitions are made of, with explanations.
        def logic_words(ctx, _p)
          ctx.require!("build")
          { "fields" => LG::RECORD_TYPES.transform_values { |f| f.to_h { |k, t| [k, { "type" => t.to_s, "help" => LG::Schema::FIELD_DOCS[k] }.compact] } },
            "events" => LG::Events::DEFS.values.map { |d| { "name" => d.name, "cat" => d.cat, "before" => d.before, "doc" => d.doc, "roles" => d.roles.keys.map(&:to_s), "data" => d.data.keys.map(&:to_s) } },
            "places" => LG::Places::KINDS,
            "actions" => logic.actions.all.values.map { |a| { "name" => a.name, "args" => a.args.to_s, "opts" => a.opts, "doc" => a.doc, "admin" => (true if a.level == :admin), "pack" => a.pack }.compact },
            "common" => LG::Actions::COMMON,
            "conditions" => YamiMUD::Gear::Conditions.keys(@engine).to_h { |k, d| [k, { "doc" => d, "kind" => (YamiMUD::Gear::Conditions::KEYS[k] || LG::Checks::KEYS[k] || [:any])[0].to_s }] },
            "values" => LG::Values::PATHS, "operators" => LG::Values::OPS.except("=="), "downtime" => LG::Schema::DOWNTIME, "owners" => LG::Schema::OWNERS, "who" => LG::Schema::WHO,
            "kinds_of_message" => @engine.presentation.kinds.all.keys }
        end

        # A definition as it stands in the editor: is it one? Nothing is saved.
        def logic_check(ctx, p)
          ctx.require!("build")
          type = str(p, "type")
          raise BadRequest, "no such type" unless LG::RECORD_TYPES.key?(type)

          where = str(p, "where", required: false) || "global"
          geo = ws.geo_draft&.geo || world.geography
          area = if where == "global" then nil
                 elsif where.start_with?("zone:") then LG::Reach.zone(where.delete_prefix("zone:"), geo, world.areas.values)
                 else where
                 end
          rec = Records.check(type, p["data"].is_a?(Hash) ? p["data"] : {})
          LG::Schema.check!(type, rec, area: area, admin: area.nil?, custom: logic.defs.custom)
          odd = YamiMUD::Gear::Conditions.unknown(rec["when"], YamiMUD::Gear::Conditions.keys(@engine))
          { "ok" => true, "asks" => rec["when"] && YamiMUD::Gear::Conditions.describe(rec["when"]), "warnings" => odd.map { |k| "no condition is called '#{k}': it never holds" } + YamiMUD::Gear::Conditions.conflicts(rec["when"]).map { |t| "#{t}: part of it never holds" } }.compact
        rescue ValidationError => e
          { "ok" => false, "error" => e.message }
        end

        # What a condition says of somebody in a place, part by part, and what
        # a list of actions would do for them. Nothing of it happens.
        def logic_preview(ctx, p)
          ctx.require!("build")
          room = p["room"].to_s.empty? ? nil : room_and_area(ctx, ref!(p, "room"))[1]
          room &&= world.room(room.id) || room
          who = preview_who(ctx, p["who"].to_s.strip, room)
          room ||= who&.room
          data = p["event"].is_a?(Hash) ? p["event"].first(32).to_h { |k, v| [k.to_s, LG::Events.plain(v)] } : {}
          run = LG::Context.new(@engine, source: "preview", actor: who, subject: who, room: room, data: data, near: str(p, "near", required: false),
                                         budget: LG::Budget.new(logic.limit("max_actions", LG::System::BUDGET).to_i), dry: true)
          run.trace = {}
          cond = p["when"]
          YamiMUD::Gear::Conditions.validate!(cond) unless cond.nil?
          out = { "who" => who&.name, "room" => room&.id }
          unless cond.nil?
            out["parts"] = run.asking { YamiMUD::Gear::Conditions.explain(@engine, who, cond, room: room) }
            met, why = run.check(cond)
            out["met"] = met ? true : false
            out["why"] = ANSI.strip(why.to_s) if !met && why
          end
          list = cond.nil? || out["met"] ? p["do"] : p["else"]
          if list.is_a?(Array) && !list.empty?
            LG::Actions.validate!(list, custom: logic.defs.custom)
            begin
              out["would"] = logic.actions.preview(run, list).map { |l| ANSI.strip(l) }
            rescue ValidationError => e
              out["refused"] = ANSI.strip(e.message)
            end
          end
          out
        end

        # Themselves in the game, somebody by name (administrators), an NPC or item by its id.
        def preview_who(ctx, name, room)
          return world.players.find { |c| c.account_name == ctx.account.name } if name.empty? || name == "me"

          e = name.include?("-") ? world.find(name) : world.character(name)
          e ||= room&.npcs&.find { |n| n.proto_id == name.downcase }
          raise NotFound, "nobody called #{name} is in the game" unless e
          raise PermissionDenied, "other players need admin" if e.is_a?(Character) && e.account_name != ctx.account.name && !ctx.can?("admin")

          live_entity!(ctx, e) unless e.is_a?(Character)
          e
        end

        def logic_timers(ctx, p)
          ctx.require!("build")
          list = logic.timers.views.select { |v| logic_visible?(ctx, "timer", v["timer"]) }
          page(p, list, default: 200, max: 1000).merge("now" => Time.now.to_f, "orphans" => logic.timers.orphans.size)
        end

        # Definitions of areas are their builders', all others the administrators'.
        def logic_visible?(ctx, type, key)
          return true if ctx.can?("admin")

          a = logic.defs.get(type, key)&.area
          a && world.areas[a] ? area_visible?(ctx, world.areas[a]) : false
        end

        def logic_timer(ctx, p)
          ctx.require!("build")
          name = str(p, "name")
          what = str(p, "do")
          raise BadRequest, "do: start, restart, stop, suspend or resume" unless %w[start restart stop suspend resume].include?(what)

          t = logic.timers
          key = t[name] ? t[name]["def"] : name
          raise NotFound, "no timer #{name}" unless logic.defs.get("timer", key)
          raise PermissionDenied, "the timer #{name}" unless logic_visible?(ctx, "timer", key)

          t[name] && name.include?("@") && !what.end_with?("start") ? t.public_send(:"#{what}!", name) : t.command(key, what)
          Log.audit("LOGIC #{ctx.account.name} timer #{what} #{name} (studio)")
          { "timer" => t.view(name) }
        end

        # What ran, what did not and why.
        def logic_journal(ctx, p)
          ctx.require!("build")
          name = str(p, "name", required: false)
          rows = logic.tracer.recent(name: name, result: str(p, "result", required: false), about: str(p, "about", required: false), limit: 500)
          rows = rows.select { |r| logic_visible?(ctx, r.kind, r.name.split("@").first) }
          { "rows" => rows.first(int(p, "limit", 100).clamp(1, 500)).map(&:to_h), "words" => LG::Tracer::WORDS, "stats" => logic.stats_h }
        end

        def logic_switch(ctx, p)
          ctx.require!("build")
          t = logic.trigger(str(p, "trigger")) or raise NotFound, "no trigger #{p['trigger']}"
          raise PermissionDenied, "the trigger #{t.key}" unless logic_visible?(ctx, "trigger", t.key)

          logic.switch!(t, p["on"] == true, by: ctx.account.name)
          Log.audit("LOGIC #{ctx.account.name} switches trigger #{t.key} #{p['on'] == true ? 'on' : 'off'} (studio)")
          { "trigger" => t.key, "off" => logic.off?(t.key) }
        end
      end
    end
  end
end
