# frozen_string_literal: true

module YamiMUD
  module Logic
    # How far a builder's record reaches: one area, or the areas of a zone and
    # the zones in it. Records of administrators and packs have none (nil):
    # they reach everywhere.
    Reach = Struct.new(:what, :name, :areas, :zones) do
      def self.of(area) = area.nil? || area.is_a?(Reach) ? area : new("area", area.to_s, [area.to_s], [])

      # A zone with everything in it, as the geography and the areas are.
      def self.zone(key, geo, areas)
        zones = [key.to_s]
        zones.each { |z| geo.children(z).each { |c| zones << c.key unless zones.include?(c.key) } }
        new("zone", key.to_s, areas.select { |a| zones.include?(a.parent.to_s) }.map(&:key).sort, zones.sort)
      end

      def area?(key) = areas.include?(key.to_s)
      def zone?(key) = zones.include?(key.to_s)
      # A definition of the same place, or of a part of it.
      def own?(defn) = (defn.area ? area?(defn.area) : defn.origin.start_with?("zone:") && zone?(defn.origin.delete_prefix("zone:")))
      def to_s = name
    end

    # A definition that is in order as far as it goes, and lacks something. In
    # the game it is written one field after the other: it is kept meanwhile,
    # said to be unfinished, and does nothing.
    class Incomplete < ValidationError; end

    # What definitions are made of. Packs declare them (Logic::PackDSL),
    # builders keep the same fields as records: global ones, a zone's or an
    # area's. Checked when they are written, never only when they run.
    module Schema
      RECORD_TYPES = {
        "rule" => { "name" => :string, "description" => :text, "when" => :json, "why" => :string, "notes" => :text },
        "trigger" => { "name" => :string, "description" => :text, "on" => :string, "attach" => :list_text, "who" => :id, "when" => :json, "do" => :json, "else" => :json,
                       "priority" => :int, "cooldown" => :num, "cooldown_for" => :id, "limit" => :int, "limit_for" => :id, "once" => :bool, "chance" => :num,
                       "success" => :text, "success_others" => :text, "failure" => :text, "failure_others" => :text, "refuse" => :bool,
                       "enabled" => :bool, "notes" => :text },
        "action_script" => { "name" => :string, "description" => :text, "when" => :json, "do" => :json, "else" => :json, "notes" => :text },
        "timer" => { "name" => :string, "description" => :text, "every" => :string, "after" => :string, "at" => :string, "times" => :int, "when" => :json, "do" => :json,
                     "script" => :string, "start" => :id, "owner" => :id, "downtime" => :id, "catch_up" => :int, "enabled" => :bool, "notes" => :text }
      }.freeze
      KINDS = RECORD_TYPES.keys.freeze
      FIELD_DOCS = {
        "name" => "what it is called in lists", "description" => "what it is for", "notes" => "for other builders", "enabled" => "false: it does not run",
        "on" => "what it waits for (enter, before_move, timer, custom:name...)", "attach" => "where it is (room:x, npc:x, area:x...), or empty: things name it themselves",
        "who" => "whose doing counts: players (unless given), npcs or anyone", "when" => "the condition that has to hold", "do" => "what happens then",
        "else" => "what happens if the condition does not hold", "priority" => "higher ones come first (0)", "cooldown" => "seconds until it can run again",
        "cooldown_for" => "each (unless given: for everybody by themselves) or all", "limit" => "how often it may run at all", "limit_for" => "each (unless given) or all",
        "once" => "the same as a limit of 1", "chance" => "percent", "success" => "what they are told when it ran", "success_others" => "what the others in the room are told",
        "failure" => "what they are told when the condition does not hold", "failure_others" => "the same for the others",
        "refuse" => "before something happens: a condition that does not hold refuses it", "every" => "how often: 30s, 10m, 2h, 1d", "after" => "the first time, if not after one interval",
        "at" => "once, at a time (2027-06-01T12:00:00Z)", "times" => "how often, then it is over", "script" => "the script it runs (or do)",
        "start" => "auto: by itself (unless given); manual: when an action starts it", "owner" => "world, area or zone (where the record is, unless given); entity: each thing it is started for",
        "downtime" => "while the server is down: pause (unless given: time stands still), resume (one run if it was due), skip (the missed runs are lost) or catch_up",
        "catch_up" => "at most so many missed runs (10)", "why" => "what is said when it does not hold"
      }.freeze
      ID = /\A[a-z][a-z0-9_]{0,31}\z/
      WHO = %w[players npcs anyone].freeze
      EACH = %w[each all].freeze
      DOWNTIME = %w[pause resume skip catch_up].freeze
      OWNERS = %w[world area zone entity].freeze
      MIN_EVERY = 1.0
      SPAN = /\A(\d+(?:\.\d+)?)\s*(s|m|h|d)?\z/

      module_function

      # "90", "30s", "10m", "2h", "1d" in seconds.
      def span(text, what = "time")
        return text.to_f if text.is_a?(Numeric) && text.positive?

        m = SPAN.match(text.to_s.strip.downcase) or raise ValidationError, "#{what}: write 30s, 10m, 2h or 1d"
        s = m[1].to_f * { nil => 1, "s" => 1, "m" => 60, "h" => 3600, "d" => 86_400 }[m[2]]
        raise ValidationError, "#{what}: at most 400 days" if s > 400 * 86_400

        s
      end

      # A pack's values as a record would have them (Records.check does the same for builders).
      def coerce(type, data)
        fields = RECORD_TYPES.fetch(type)
        data.each_with_object({}) do |(k, v), out|
          f = fields[k.to_s] or raise ValidationError, "#{type} has no field '#{k}' (fields: #{fields.keys.join(', ')})"
          # (a rule may simply be true or false)
          x = k.to_s == "when" && [true, false].include?(v) ? v : Records.field(f, k, v)
          out[k.to_s] = x unless x.nil?
        end
      end

      def moment(text)
        Time.iso8601(text.to_s.strip).to_f
      rescue ArgumentError
        raise ValidationError, "at: write a time like 2027-06-01T12:00:00Z"
      end

      # area: whose record it is (an area's key, or a Reach); admin: global, or a pack's.
      def check!(type, r, area: nil, admin: true, custom: {}, code: false)
        area = Reach.of(area)
        case type
        when "rule"
          raise Incomplete, "a rule needs a condition (when)" if r["when"].nil?

          cond!(r["when"], "when")
        when "trigger" then trigger!(r, area, admin, custom, code)
        when "action_script"
          cond!(r["when"], "when")
          lists!(r, area, admin, custom)
          raise Incomplete, "a script needs something to do (do)" if r["do"].nil?
        when "timer" then timer!(r, area, admin, custom, code)
        end
        r
      end

      def cond!(c, what) = c.nil? || YamiMUD::Gear::Conditions.validate!(c, what)
      def lists!(r, area, admin, custom) = %w[do else].each { |k| Actions.validate!(r[k], k, area: area, admin: admin, custom: custom) if r[k] }

      def trigger!(r, area, admin, custom, code)
        d = r["on"].to_s.empty? ? nil : Events.find(r["on"])&.first || raise(ValidationError, "on: '#{r['on']}' is no event for triggers (known: #{Events.names.join(', ')})")
        places = Array(r["attach"])
        raise ValidationError, "attach: at most 20 places" if places.size > 20

        places.each { |p| Places.check!(p, area) }
        one_of!(r, "who", WHO)
        one_of!(r, "cooldown_for", EACH)
        one_of!(r, "limit_for", EACH)
        raise ValidationError, "refuse: '#{r['on']}' comes after something has happened" if r["refuse"] && d && !d.before
        raise ValidationError, "priority is -1000 to 1000" if r["priority"] && !r["priority"].to_i.between?(-1000, 1000)
        raise ValidationError, "chance is 0 to 100" if r["chance"] && !r["chance"].to_f.between?(0, 100)

        %w[cooldown limit].each { |k| raise ValidationError, "#{k} is not below 0" if r[k] && r[k].to_f.negative? }
        cond!(r["when"], "when")
        lists!(r, area, admin, custom)
        raise Incomplete, "a trigger needs to know what it is on (on)" if d.nil?
        raise Incomplete, "refuse needs a condition (when)" if r["refuse"] && r["when"].nil?
        return if code || r["do"] || r["refuse"] || r["success"] || r["success_others"]

        raise Incomplete, "a trigger needs something to do (do, success or refuse)"
      end

      def timer!(r, area, admin, custom, code)
        given = %w[every after at].select { |k| r[k] }
        raise ValidationError, "at stands alone: once, at a time" if r["at"] && given.size > 1

        raise ValidationError, "every is at least #{MIN_EVERY.to_i} second" if r["every"] && span(r["every"], "every") < MIN_EVERY
        span(r["after"], "after") if r["after"]
        moment(r["at"]) if r["at"]
        raise ValidationError, "times is at least 1" if r["times"] && r["times"].to_i < 1
        raise ValidationError, "start is auto or manual" if r["start"] && !%w[auto manual].include?(r["start"])

        one_of!(r, "downtime", DOWNTIME)
        one_of!(r, "owner", OWNERS)
        raise ValidationError, "a timer of each entity is started by an action (start: manual)" if r["owner"] == "entity" && r["start"] == "auto"
        raise ValidationError, "catch_up is 1 to 1000" if r["catch_up"] && !r["catch_up"].to_i.between?(1, 1000)

        cond!(r["when"], "when")
        Actions.validate!(r["do"], "do", area: area, admin: admin, custom: custom) if r["do"]
        raise Incomplete, "a timer needs to know when (every, after or at)" if given.empty?
        raise Incomplete, "a timer needs something to do (do or script)" unless code || r["do"] || r["script"]
      end

      def one_of!(r, key, list)
        raise ValidationError, "#{key} is #{list.join(', ')}" if r[key] && !list.include?(r[key].to_s)
      end
    end

    RECORD_TYPES = Schema::RECORD_TYPES

    # (Records.check; where the record is, is checked with the references:
    # Logic::Checker, Registry)
    def self.check_record(type, rec)
      Schema.check!(type, rec)
    rescue Incomplete
      rec
    end
  end
end
