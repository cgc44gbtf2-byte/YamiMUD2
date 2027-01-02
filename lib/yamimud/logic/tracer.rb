# frozen_string_literal: true

module YamiMUD
  module Logic
    # What triggers and timers did, for whoever builds them: how often, when
    # last, how long it took and why it did not run. The last runs are kept in
    # memory, a bounded number of them; what players write is never in there.
    #
    # Staff may follow one trigger, timer, event or thing for a while
    # ('trigger trace'): each run is then told to them as it happens.
    class Tracer
      KEEP = 500
      MINUTES = 10
      MAX_LINES = 300
      PER_SECOND = 20
      Row = Struct.new(:at, :kind, :name, :event, :result, :why, :ms, :actor, :subject, :room, :place) do
        def to_h = super.compact.transform_keys(&:to_s)
      end
      Count = Struct.new(:runs, :checked, :errors, :ms, :max, :last_at, :last) do
        def to_h = super.compact.transform_keys(&:to_s)
      end
      WORDS = { "ran" => "ran", "condition" => "condition not met", "refused" => "refused it", "cooldown" => "cooling down", "limit" => "used up", "chance" => "not this time",
                "undone" => "taken back", "error" => "failed", "recursion" => "already running", "too_often" => "too often", "too_deep" => "too deep" }.freeze

      attr_reader :rows, :counts

      def initialize(system)
        @system = system
        @rows = []
        @counts = {}
        @watch = {}.compare_by_identity
      end

      def note(live, ctx, result, why: nil, ms: nil, place: nil)
        name = live.key
        c = (@counts[name] ||= Count.new(0, 0, 0, 0.0, 0.0))
        c.checked += 1
        c.runs += 1 if result == "ran"
        c.errors += 1 if result == "error"
        if ms
          c.ms += ms
          c.max = ms if ms > c.max
        end
        c.last_at = @system.now.round(1)
        c.last = result
        h = ctx&.to_h || {}
        row(Row.new(c.last_at, "trigger", name, live.defn["on"], result, why && ANSI.strip(why.to_s)[0, 200], ms&.round(3), h["actor"], h["subject"], h["room"], place), ctx)
      end

      def timer(name, defn, result, why: nil, ms: nil, subject: nil)
        c = (@counts["timer #{defn.key}"] ||= Count.new(0, 0, 0, 0.0, 0.0))
        c.checked += 1
        c.runs += 1 if result == "ran"
        c.errors += 1 if result == "error"
        c.ms += ms.to_f
        c.max = ms if ms.to_f > c.max
        c.last_at = @system.now.round(1)
        c.last = result
        row(Row.new(c.last_at, "timer", name, nil, result, why && ANSI.strip(why.to_s)[0, 200], ms&.round(3), nil, subject.is_a?(Character) ? subject.name : subject&.id, nil, nil), nil)
      end

      def row(r, ctx)
        @rows << r
        @rows.shift if @rows.size > KEEP
        tell(r, ctx) unless @watch.empty?
      end

      def count(name) = @counts[name]

      # The last runs, newest first: of a trigger or timer, a result, a thing or a room.
      def recent(name: nil, result: nil, about: nil, limit: 50)
        out = []
        @rows.reverse_each do |r|
          next if name && r.name != name
          next if result && r.result != result
          next if about && ![r.actor, r.subject, r.room].include?(about)

          out << r
          break if out.size >= limit
        end
        out
      end

      # -- following --------------------------------------------------------------------------------------

      Watch = Struct.new(:what, :name, :ends, :left, :second, :shown)

      # what: "trigger", "timer", "event", "thing" or "all".
      def follow(session, what, name = nil)
        @watch[session] = Watch.new(what, name, @system.mono + (MINUTES * 60), MAX_LINES, 0, 0)
      end

      def unfollow(session) = @watch.delete(session)
      def following(session) = @watch[session]

      def tell(r, ctx)
        return if @telling

        @telling = true
        text = nil
        @watch.to_a.each do |s, w|
          next @watch.delete(s) if s.closed? || !Permissions.allowed?(s.account&.role, "build")
          next end!(s, "#{MINUTES} minutes are up") if @system.mono > w.ends
          next end!(s, "#{MAX_LINES} lines shown") if w.left <= 0
          next unless wanted?(w, r, ctx)
          next unless may_see?(s, r)

          sec = @system.mono.to_i
          w.second == sec ? w.shown += 1 : (w.second = sec) && (w.shown = 1)
          next if w.shown > PER_SECOND

          w.left -= 1
          text ||= line(r)
          s.send_line("{cyan}[logic]{x} #{text}")
        end
      ensure
        @telling = false
      end

      def end!(session, why)
        @watch.delete(session)
        session.send_line("{cyan}[logic]{x} No longer following: #{why}.")
      end

      def wanted?(w, r, ctx)
        case w.what
        when "all" then true
        when "trigger", "timer" then r.kind == w.what && (r.name == w.name || r.name.split("@").first == w.name)
        when "event" then r.event == w.name
        when "thing" then [r.actor, r.subject, r.room].include?(w.name) || (ctx && [ctx.actor, ctx.subject, ctx.target, ctx.item].compact.any? { |x| x.respond_to?(:id) && x.id == w.name })
        end
      end

      # Builders see what belongs to areas they build; administrators everything.
      def may_see?(session, r)
        return true if Permissions.allowed?(session.account.role, "admin")

        d = @system.defs.get(r.kind == "timer" ? "timer" : "trigger", r.name.split("@").first)
        d&.area ? @system.world.areas[d.area]&.builder?(session.account.name) : d&.pack.nil? == false
      end

      def line(r)
        "#{ANSI.escape(r.name)}#{" on #{r.event}" if r.event}#{" by #{ANSI.escape(r.actor)}" if r.actor}#{" at #{r.room}" if r.room}: #{WORDS[r.result] || r.result}" \
          "#{" (#{ANSI.escape(r.why)})" if r.why}#{format(' %.2f ms', r.ms) if r.ms}"
      end

      # (Engine#tidy_up!)
      def tidy(sweep)
        sweep.things(@watch)
        sweep.drop(@counts) { |n, _| @system.defs.get(n.start_with?("timer ") ? "timer" : "trigger", n.delete_prefix("timer ")).nil? }
      end
    end
  end
end
