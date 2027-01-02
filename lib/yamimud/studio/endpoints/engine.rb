# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Engine page (docs/STUDIO.md, docs/OPERATIONS.md#diagnostics), for
      # administrators: the same as the `engine` command. What is expensive
      # (the heap, measuring events) happens only when it is asked for, and not
      # again at once.
      module EngineRoom
        ROUTES = [
          ["GET", "/api/engine/state", :engine_state], ["GET", "/api/engine/event", :engine_event], ["POST", "/api/engine/events", :engine_events, true],
          ["GET", "/api/engine/connection", :engine_connection], ["POST", "/api/engine/snapshot", :engine_snapshot, true], ["GET", "/api/engine/compare", :engine_compare],
          ["POST", "/api/engine/diagnostics", :engine_diagnostics, true]
        ].freeze
        PAGES = %w[health memory objects timers events storage network].freeze

        def diagnostics = @engine.diagnostics

        def engine_state(ctx, p)
          ctx.require!("admin")
          d = diagnostics
          want = p["page"].to_s.empty? ? %w[health] : p["page"].to_s.split(",") & PAGES
          want.to_h do |page|
            [page, case page
                   when "health" then { "rows" => d.health, "version" => VERSION, "up" => (Time.now - @engine.started_at).round }
                   when "memory" then d.memory.merge("stores" => d.stores(40), "history" => d.samples)
                   when "objects" then d.objects
                   when "timers" then d.timers
                   when "events" then d.events.merge("top" => d.probe.top(30), "often" => d.probe.events(30), "trace" => d.probe.rows.last(200).map { |r| r.to_h.transform_keys(&:to_s) })
                   when "storage" then d.storage
                   when "network" then { "totals" => d.network.totals, "connections" => network_rows(ctx) }
                   end]
          end.merge("snapshots" => d.snapshots.map { |n, s| { "name" => n, "at" => s["at"] } })
        end

        # (an administrator sees players, an owner everybody: as with `gmcp`)
        def network_rows(ctx)
          diagnostics.network.list.select { |r| (s = @engine.sessions[r["id"]]) && may_look?(ctx, s) }
        end

        def may_look?(ctx, session) = session.account.nil? || session.account.name == ctx.account.name || Permissions.can_manage?(ctx.account.role, session.account.role)

        def engine_event(ctx, p)
          ctx.require!("admin")
          name = str(p, "event")
          { "event" => name, "handlers" => diagnostics.handlers(name) }
        end

        def engine_events(ctx, p)
          ctx.require!("admin")
          pr = diagnostics.probe
          minutes = (num(p, "minutes", Diagnostics::Probe::MINUTES) || 1).to_f
          case str(p, "do")
          when "measure" then pr.measure!(minutes)
          when "trace"
            what = { "event" => str(p, "event", required: false), "thing" => str(p, "thing", required: false) }.reject { |_, v| v.to_s.empty? }
            pr.trace!(what, minutes: minutes)
            Log.audit("DIAGNOSTICS #{ctx.account.name} traces events #{what} (studio)")
          when "stop" then pr.stop!
          when "enable"
            e = @engine.events.disabled[int(p, "number", -1)] or raise NotFound, "no such handler"
            @engine.events.enable!(e)
            Log.audit("DIAGNOSTICS #{ctx.account.name} switches the handler of #{e[:owner]} for #{e[:event]} on again (studio)")
          else raise BadRequest, "do: measure, trace, stop or enable"
          end
          pr.state
        end

        def engine_connection(ctx, p)
          ctx.require!("admin")
          s = @engine.sessions[int(p, "id", -1)] or raise NotFound, "no such connection"
          raise PermissionDenied, "staff of your rank" unless may_look?(ctx, s)

          diagnostics.network.one(s)
        end

        def engine_snapshot(ctx, p)
          ctx.require!("admin")
          { "name" => diagnostics.snapshot!(str(p, "name", required: false)) }
        end

        def engine_compare(ctx, p)
          ctx.require!("admin")
          diagnostics.compare(str(p, "from", required: false), str(p, "to", required: false)).tap { |c| c["rows"] = c["rows"].first(300) }
        end

        def engine_diagnostics(ctx, p)
          ctx.require!("admin")
          { "findings" => diagnostics.findings(deep: p["deep"] == true, by: ctx.account.name) }
        end
      end
    end
  end
end
