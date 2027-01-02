# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # Content exchange (docs/STUDIO.md, docs/EXCHANGE.md): world content out
      # of this game and into it as files, what hangs on what, and parts of
      # packs reloaded. An import is planned first; carrying the plan out is a
      # request of its own, and can be taken back.
      module ExchangeRoom
        ROUTES = [
          ["GET", "/api/exchange/state", :exchange_state], ["POST", "/api/exchange/export", :exchange_export], ["POST", "/api/exchange/upload", :exchange_upload, true],
          ["POST", "/api/exchange/plan", :exchange_plan, true], ["POST", "/api/exchange/import", :exchange_import, true], ["POST", "/api/exchange/undo", :exchange_undo, true],
          ["GET", "/api/exchange/uses", :exchange_uses], ["POST", "/api/exchange/reload", :exchange_reload, true]
        ].freeze
        MAX_PARTS = 400

        def exchange = @engine.exchange

        def exchange_state(ctx, _p)
          ctx.require!("build")
          out = { "admin" => ctx.can?("admin"), "owner" => ctx.can?("owner"), "areas" => working_areas(ctx).map { |a| { "key" => a.key, "name" => ANSI.strip(a.name), "pack" => @engine.loader.area_pack(a.key) }.compact }.sort_by { |a| a["key"] },
                  "types" => Records.types.keys.sort }
          return out unless ctx.can?("admin")

          out.merge("packs" => @engine.loader.loaded.keys, "zones" => world.geography.zones.values.map { |z| { "key" => z.key, "name" => z.name } }, "files" => exchange.files, "parts" => YamiMUD::Content::Selective::PARTS.transform_values { |v| v[:doc] },
                    "imports" => exchange.log.reverse.map { |e| e.except("before").merge("areas" => e["before"]["areas"].keys) })
        end

        def exchange_export(ctx, p)
          ctx.require!("build")
          what = Array(p["what"]).map(&:to_s).first(200)
          unless ctx.can?("admin")
            what.each do |s|
              a = world.areas[YamiMUD::Exchange::Exporter.area_of(s.downcase).to_s]
              raise PermissionDenied, "#{s} (only areas that you build)" unless a && area_visible?(ctx, a)
            end
          end
          doc = exchange.export(what, name: str(p, "name", required: false), description: str(p, "description", required: false), version: str(p, "version", required: false))
          format = p["format"].to_s.start_with?("y") ? "yaml" : "json"
          Log.audit("CONTENT EXPORT #{what.join(' ')} by #{ctx.account.name} (studio)")
          out = { "summary" => YamiMUD::Exchange::Bundle.summary(doc["content"]), "requires" => doc["requires"], "left_out" => doc["left_out"] || [], "format" => format }
          return out.merge("file" => exchange.write(doc, str(p, "file"), format)) if p["file"] && ctx.can?("admin")

          out.merge("text" => YamiMUD::Exchange::Bundle.dump(doc, format))
        end

        # A file in pieces (a request has a limit): {"id", "part": 0.., "of", "text"}.
        def exchange_upload(ctx, p)
          ctx.require!("admin")
          of = int(p, "of", 1)
          part = int(p, "part", 0)
          raise BadRequest, "at most #{MAX_PARTS} parts" unless of.between?(1, MAX_PARTS) && part.between?(0, of - 1)

          @uploads ||= {}
          @uploads.delete_if { |_, u| Time.now - u[:at] > 600 }
          key = [ctx.account.name, str(p, "id")[0, 40]]
          raise ValidationError, "too many files at once" if !@uploads.key?(key) && @uploads.size >= 5

          u = @uploads[key] ||= { at: Time.now, parts: {}, bytes: 0 }
          text = str(p, "text", required: false).to_s
          u[:bytes] += text.bytesize - u[:parts][part].to_s.bytesize
          raise ValidationError, "the file is too large" if u[:bytes] > YamiMUD::Exchange::MAX_BYTES

          u[:parts][part] = text
          u[:at] = Time.now
          { "received" => u[:parts].size, "of" => of, "complete" => u[:parts].size == of }
        end

        def exchange_plan(ctx, p)
          ctx.require!("admin")
          doc = if p["upload"]
                  u = (@uploads || {})[[ctx.account.name, p["upload"].to_s[0, 40]]] or raise NotFound, "no such upload"
                  YamiMUD::Exchange::Bundle.parse(u[:parts].sort.map(&:last).join)
                elsif p["file"] then exchange.read(str(p, "file"))
                else YamiMUD::Exchange::Bundle.parse(str(p, "text"))
                end
          names = p["names"].is_a?(Hash) ? p["names"].first(50).to_h { |k, v| [k.to_s.downcase, v.to_s.downcase] } : {}
          plan = YamiMUD::Exchange::Importer.new(@engine).plan(doc, names: names, on_conflict: str(p, "on_conflict", required: false) || "stop", by: ctx.account.name)
          areas = Array(doc.dig("content", "areas")).map { |a| a["key"] } + Array(doc.dig("content", "parts")).map { |a| a["area"] } + Array(doc.dig("content", "zones")).map { |z| z["key"] }
          { "number" => exchange.keep(plan), "names" => areas.uniq, "requires" => doc["requires"] }.merge(plan.to_h)
        end

        def exchange_import(ctx, p)
          ctx.require!("admin")
          { "import" => exchange.import!(int(p, "number", -1), by: ctx.account.name) }
        end

        def exchange_undo(ctx, p)
          ctx.require!("admin")
          exchange.undo!(int(p, "id", -1), by: ctx.account.name)
          { "undone" => int(p, "id") }
        end

        # What names a thing, and what it names itself.
        def exchange_uses(ctx, p)
          ctx.require!("build")
          kind = str(p, "kind").downcase
          id = str(p, "id").downcase
          dep = YamiMUD::Content::Dependencies.new(@engine)
          kind = "item" if kind == "object"
          users = dep.users(kind, id)
          unless ctx.can?("admin")
            users = users.select { |u| (a = u[/ ([a-z0-9_]+):/, 1]).nil? || world.areas[a].nil? || area_visible?(ctx, world.areas[a]) }
          end
          { "kind" => kind, "id" => id, "users" => users, "uses" => dep.uses(kind, id).first(300).map { |k, v| { "kind" => k, "id" => v } } }
        end

        # Parts of a pack (YamiMUD::Content::Selective), or what they would change.
        def exchange_reload(ctx, p)
          ctx.require!("owner")
          sel = YamiMUD::Content::Selective.new(@engine)
          plan = sel.plan(str(p, "pack"), Array(p["parts"]).map(&:to_s), by: ctx.account.name)
          out = plan.to_h
          return out unless p["apply"] == true

          sel.apply!(plan)
          Log.audit("RELOAD #{plan.pack} (#{plan.parts.join(', ')}) by #{ctx.account.name} (studio)")
          out["applied"] = true
          out["number"] = exchange.keep(plan.world) if plan.world&.changes?
          out
        rescue ContentError => e
          raise ValidationError, e.message
        end
      end
    end
  end
end
