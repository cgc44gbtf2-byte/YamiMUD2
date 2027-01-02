# frozen_string_literal: true

module YamiMUD
  module Diagnostics
    # Watches the event bus while staff ask for it (docs/OPERATIONS.md#diagnostics):
    #
    #   measure   how often each handler runs, how long it takes, what it cancels
    #   trace     which events are published, about what, and who cancels them
    #
    # Each ends by itself after a while; nothing is measured otherwise. Only
    # names and ids are kept, never what somebody wrote.
    class Probe
      KEEP = 400
      MINUTES = 10
      MAX_MINUTES = 60
      # Payloads in which people's own words are.
      PRIVATE = %i[message text line raw password package data input command].freeze

      Count = Struct.new(:runs, :ms, :max, :cancelled, :last_at)
      Row = Struct.new(:at, :event, :about, :handlers, :ms, :cancelled_by, :reason)

      attr_reader :counts, :rows, :what, :since

      def initialize(engine)
        @engine = engine
        @counts = {}.compare_by_identity # subscription => Count
        @events = Hash.new { |h, k| h[k] = Count.new(0, 0.0, 0.0, 0, nil) }
        @rows = []
        @tellers = {}.compare_by_identity
      end

      def bus = @engine.events
      def mono = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      def on? = bus.probe.equal?(self)
      def measuring? = on? && @measuring ? true : false
      def tracing? = on? && !@what.nil?
      def seconds_left = on? ? [(@until - mono).round, 0].max : 0

      def measure!(minutes = MINUTES)
        @counts.clear
        @events.clear
        @measuring = true
        begin!(minutes)
      end

      # what: {"event" => "enter..."} (names of the bus), {"thing" => id or a
      # character's name} or {} for every event.
      def trace!(what, session: nil, minutes: MINUTES)
        @what = what
        @rows = []
        @tellers[session] = 300 if session
        begin!(minutes)
      end

      def begin!(minutes)
        @since = Time.now.to_f
        seconds = minutes.to_f.clamp(0.1, MAX_MINUTES) * 60
        @until = mono + seconds
        @task&.cancel!
        @task = @engine.scheduler.after(seconds, name: "diagnostics: end of measuring") { stop! }
        bus.probe = self
        true
      end

      # What was found stays to be looked at until the next time.
      def stop!
        @task&.cancel!
        @task = nil
        was = on?
        bus.probe = nil if was
        @tellers.each_key { |s| s.send_line("{cyan}[events]{x} The trace has ended.") unless s.closed? }
        @tellers.clear
        @measuring = false
        @what = nil
        was
      end

      # -- from the bus ---------------------------------------------------------------------------------

      def delivered(sub)
        return yield unless @measuring

        t = mono
        begin
          yield
        ensure
          note(@counts[sub] ||= Count.new(0, 0.0, 0.0, 0, nil), (mono - t) * 1000.0)
        end
      end

      def note(c, ms)
        c.runs += 1
        c.ms += ms
        c.max = ms if ms > c.max
        c.last_at = Time.now.to_f
      end

      def published(event, handlers, ms, cancelled_by)
        if @measuring
          note(c = @events[event.name], ms)
          if cancelled_by
            c.cancelled += 1
            (@counts[cancelled_by] ||= Count.new(0, 0.0, 0.0, 0, nil)).cancelled += 1
          end
        end
        return if @what.nil? || @telling || !wanted?(event)

        row = Row.new(Time.now.to_f, event.name.to_s, about(event), handlers, ms.round(3), cancelled_by && owner_name(cancelled_by.owner), event.cancel_reason && ANSI.strip(event.cancel_reason.to_s)[0, 120])
        @rows << row
        @rows.shift if @rows.size > KEEP
        tell(row)
      end

      def wanted?(event)
        return event.name.to_s == @what["event"] if @what["event"]
        return true unless (id = @what["thing"])

        event.data.any? { |_, v| ref(v) == id }
      end

      def about(event)
        event.data.filter_map do |k, v|
          next if PRIVATE.include?(k)

          r = ref(v)
          "#{k} #{r}" if r
        end.first(8).join(", ")
      end

      def ref(v)
        case v
        when Character then v.name
        when Entity, Area then v.respond_to?(:key) ? v.key : v.id
        when Session then v.character&.name || "connection #{v.id}"
        when Symbol, Integer, Float, true, false then v.to_s
        when String then v.match?(/\A[a-z0-9_:\-]{1,60}\z/) ? v : nil
        when Exit then v.direction
        end
      end

      def tell(row)
        return if @tellers.empty?

        @telling = true
        text = nil
        @tellers.to_a.each do |s, left|
          next @tellers.delete(s) if s.closed? || !Permissions.allowed?(s.account&.role, "admin")
          next (@tellers.delete(s) && s.send_line("{cyan}[events]{x} 300 lines shown; the rest is in 'engine events log'.")) if left <= 0

          @tellers[s] = left - 1
          s.send_line("{cyan}[events]{x} #{text ||= ANSI.escape(line(row))}")
        end
      ensure
        @telling = false
      end

      def line(row)
        "#{row.event}#{" (#{row.about})" unless row.about.empty?}: #{row.handlers} handler#{'s' unless row.handlers == 1}, #{format('%.2f', row.ms)} ms" \
          "#{", refused by #{row.cancelled_by}#{" (#{row.reason})" if row.reason}" if row.cancelled_by}"
      end

      # -- what was measured ----------------------------------------------------------------------------

      def owner_name(owner)
        case owner
        when nil then "the engine"
        when Symbol, String then owner.to_s
        else owner.class.name.to_s.split("::").last
        end
      end

      def count_h(c) = { "runs" => c.runs, "ms" => c.ms.round(2), "mean" => (c.runs.zero? ? 0.0 : c.ms / c.runs).round(4), "max" => c.max.round(3), "cancelled" => c.cancelled, "last_at" => c.last_at }

      # The handlers that took longest, together.
      def top(limit = 20)
        @counts.sort_by { |_, c| -c.ms }.first(limit).map { |sub, c| { "event" => sub.event.to_s, "owner" => owner_name(sub.owner), "priority" => sub.priority }.merge(count_h(c)) }
      end

      def events(limit = 20) = @events.sort_by { |_, c| -c.runs }.first(limit).map { |n, c| { "event" => n.to_s }.merge(count_h(c)) }

      def state
        { "on" => on?, "measuring" => measuring?, "tracing" => tracing? ? @what : nil, "seconds_left" => seconds_left, "since" => @since, "kept" => @rows.size }.compact
      end
    end
  end
end
