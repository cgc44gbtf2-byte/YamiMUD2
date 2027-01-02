# frozen_string_literal: true

module YamiMUD
  module Diagnostics
    # One connection or all of them, for staff: what was agreed on, what
    # waits, what is held back. Nothing that somebody wrote, no passwords and
    # no keys. Who may see whom is as for GmcpWatch.
    class Network
      def initialize(engine)
        @engine = engine
      end

      def may_see?(watcher, session) = @engine.gmcp_watch.allowed?(watcher, session)

      # {"id", "who", "waiting", ...} of every connection, those with the most waiting first.
      def list(watcher = nil)
        @engine.sessions.values.filter_map do |s|
          next if watcher && !may_see?(watcher, s)

          n = s.connection.numbers
          { "id" => s.id, "who" => name(s), "state" => s.state_name.to_s, "client" => s.protocols&.info&.[](:client) || "-", "transport" => s.connection.websocket? ? "web" : (s.connection.tls? ? "tls" : "telnet"),
            "waiting" => n["waiting"], "held" => n["held"], "queued" => n["queued_lines"], "dropped" => n["dropped_lines"], "full" => n["times_full"], "faults" => n["faults"].values.sum }
        end.sort_by { |r| [-r["waiting"], r["id"]] }
      end

      def totals
        all = @engine.sessions.values.map { |s| s.connection.numbers }
        { "connections" => all.size, "waiting" => all.sum { |n| n["waiting"] }, "held" => all.sum { |n| n["held"] }, "queued_lines" => all.sum { |n| n["queued_lines"] },
          "dropped_lines" => all.sum { |n| n["dropped_lines"] }, "slow" => all.count { |n| n["times_full"].positive? }, "faults" => all.sum { |n| n["faults"].values.sum },
          "reactor" => @engine.server&.selector_name.to_s, "limits" => @engine.instance_variable_get(:@rate_limiter).sizes,
          "refused" => @engine.metrics_snapshot["counters"].select { |k, _| k.match?(/refused|flood|rate|blocked/) } }
      end

      def one(session)
        pr = session.protocols
        i = pr&.info || {}
        n = session.connection.numbers
        { "id" => session.id, "who" => name(session), "state" => session.state_name.to_s, "host" => session.host, "connected" => session.connection.connected_at.to_i, "idle" => (Time.now - session.connection.last_input_at).round,
          "client" => i[:client], "transport" => i[:transport], "encrypted" => i[:tls], "terminal" => i[:terminal], "size" => i[:size], "charset" => i[:charset], "color" => i[:color]&.to_s, "mtts" => i[:mtts],
          "screen_reader" => pr&.screen_reader?, "gmcp" => i[:gmcp], "msdp" => i[:msdp], "compressed" => i[:mccp], "mxp" => i[:mxp], "prompt_marks" => i[:eor],
          "server_options" => i.dig(:options, :local), "client_options" => i.dig(:options, :remote), "supports" => pr&.gmcp_supports&.map { |k, v| "#{k} #{v}" }&.sort,
          "numbers" => n }.compact
      end

      def name(s) = s.character&.name || s.account&.name || "-"

      # Everything that goes back and forth but the words, for ten minutes at most.
      def trace!(watcher, target)
        raise ValidationError, "You may not watch them." if target.is_a?(Session) && !may_see?(watcher, target)

        Log.audit("NETWORK TRACE #{name(watcher)} watches #{target.is_a?(Session) ? name(target) : 'new connections'}")
        @engine.gmcp_watch.start(watcher, target, all: true)
      end
    end
  end
end
