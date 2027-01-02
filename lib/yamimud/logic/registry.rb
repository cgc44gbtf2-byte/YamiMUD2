# frozen_string_literal: true

module YamiMUD
  module Logic
    # A definition in force: a pack's or a builder's record. `key` is its name
    # everywhere: "bell" of a pack or a global record, "mill:bell" of the area
    # mill, and the name things are counted and switched under.
    class Def
      attr_reader :type, :key, :id, :data, :origin, :area, :reach, :pack, :block

      def initialize(type, id, data, key: id, origin: "global", area: nil, reach: nil, pack: nil, block: nil)
        @type = type
        @id = id.to_s
        @key = key.to_s
        @data = Gear.deep_freeze(data)
        @origin = origin
        @area = area
        @reach = reach
        @pack = pack
        @block = block
      end

      def [](k) = @data[k.to_s]
      def name = @data["name"] || @id.tr("_", " ").capitalize
      def on? = @data["enabled"] != false
      def to_h = @data.merge("id" => @id, "key" => @key, "origin" => @origin, "code" => (true if @block)).compact
    end

    # Every rule, trigger, script and timer in force: the packs', then the
    # builders' global, zone and area records. A global record with a pack's
    # id takes its place. One that is not valid is left out and listed in
    # `problems`.
    class Registry
      # findings: [severity, origin, "type id: what is wrong"]. An error leaves
      # the definition out; a warning is a name that leads nowhere.
      attr_reader :findings, :version, :custom, :checked

      @versions = 0
      class << self
        def next_version = (@versions += 1)
      end

      # before: the one until now. A record that is as it was there is not
      # checked again (a large world has thousands, and one of them changes).
      # geo: the draft of a geography instead of the live one.
      def initialize(content, world, geo: nil, areas: nil, before: nil)
        @version = self.class.next_version
        @findings = []
        @areas = areas
        @defs = Schema::KINDS.to_h { |k| [k, {}] }
        @custom = actions(content)
        @checked = {}
        @known = before && before.custom == @custom ? before.checked : {}
        @content_quests = content&.all(:quest)&.map { |q| q.id.to_s }
        Schema::KINDS.each { |type| content&.all(type.to_sym)&.each { |d| pack(type, d) } }
        if world
          @geo = geo ||= world.geography
          all = with_drafts(world)
          records(geo.records, "global", nil)
          geo.zones.each_value { |z| records(z.records, "zone:#{z.key}", nil, prefix: z.key, reach: Reach.zone(z.key, geo, all)) if ours?(z.records) }
          all.each { |a| records(a.records, "area:#{a.key}", a.key, prefix: a.key, reach: Reach.of(a.key)) if ours?(a.records) }
        end
        references(world)
        loops
        @known = @geo = nil
        @defs.each_value(&:freeze)
      end

      def all(type) = @defs.fetch(type.to_s)
      def each(type, &) = all(type).each_value(&)
      def empty? = @defs.all? { |_, h| h.empty? }

      # By name; an area's own first, for its own records.
      def get(type, id, near: nil)
        h = all(type)
        (near && h["#{near}:#{id}"]) || h[id.to_s]
      end

      def problems = (@problems ||= @findings.map { |_, origin, m| "#{origin} #{m}" }.freeze)

      def to_h
        { "version" => @version, "problems" => problems, "actions" => @custom.keys }.merge(@defs.transform_values { |h| h.values.map(&:to_h) })
      end

      # Conditions with a key that is none, or that contradict themselves: [severity, origin, message].
      def unknown_conditions(known)
        Schema::KINDS.flat_map do |type|
          all(type).each_value.flat_map do |d|
            list = [d["when"]]
            [d["do"], d["else"]].each { |l| actions_of(l) { |name, a| list << a["when"] << (a["if"] if name == "if") } }
            list.compact!
            YamiMUD::Gear::Conditions.unknown(list, known).map { |k| ["warning", d.origin, "#{type} #{d.id}: no condition is called '#{k}': it never holds"] } +
              list.flat_map { |c| YamiMUD::Gear::Conditions.conflicts(c) }.uniq.map { |t| ["warning", d.origin, "#{type} #{d.id}: #{t}: it never holds"] }
          end
        end
      end

      private

      # The live areas, and instead of each the draft of it that was given.
      def with_drafts(world)
        return world.areas.values unless @areas

        given = @areas.to_h { |a| [a.key, a] }
        world.areas.values.map { |a| given.delete(a.key) || a } + given.values
      end

      # Rooms and prototypes of a draft are found before the live ones.
      def room(world, id) = find(world, id, :rooms) { world.room(id) }
      def proto(world, id) = find(world, id, :prototypes) { world.prototype(id) }

      def find(_world, id, what)
        a = @areas&.find { |x| id.start_with?("#{x.key}:") }
        a ? a.public_send(what)[id] : yield
      end

      # trigger_action(:name) { |ctx, value, api| ... }
      def actions(content)
        (content&.all(:trigger_action) || []).to_h do |d|
          [d.id.to_s, Actions::Spec.new(name: d.id.to_s, args: d[:args] || :any, opts: (d[:opts] || {}).transform_keys(&:to_s), level: d[:level] || :build,
                                        doc: d[:doc].to_s, pack: d.pack, block: d.hook(:run))]
        end.freeze
      end

      def pack(type, d)
        data = d.attributes.transform_keys(&:to_s)
        code = d.hook?(:run) ? d.hook(:run) : nil
        data = Schema.check!(type, data, custom: @custom, code: !code.nil?)
        @defs[type][d.id.to_s] = Def.new(type, d.id, data, origin: "pack:#{d.pack}", pack: d.pack, block: code)
      rescue ValidationError => e
        @findings << ["error", "pack:#{d.pack}", "#{type} #{d.id}: #{e.message}"]
      end

      def ours?(all) = Schema::KINDS.any? { |k| (h = all[k]) && !h.empty? }

      def records(all, origin, area, prefix: nil, reach: nil)
        Schema::KINDS.each do |type|
          (all[type] || {}).each do |id, data|
            key = prefix ? "#{prefix}:#{id}" : id.to_s
            at = [type, origin, key]
            sum = [data, reach].hash
            old = @known[at]
            d = if old && old[0] == sum then old[1]
                else
                  rec = Records.check(type, data)
                  Schema.check!(type, rec, area: reach, admin: reach.nil?, custom: @custom)
                  Def.new(type, id, rec, key: key, origin: origin, area: area, reach: reach)
                end
            @checked[at] = [sum, d].freeze
            @defs[type][key] = d
          rescue Incomplete => e
            @findings << ["warning", origin, "#{type} #{id} is not finished and does nothing yet: #{e.message}"]
          rescue ValidationError => e
            @findings << ["error", origin, "#{type} #{id}: #{e.message}"]
          end
        end
      end

      # Names that lead nowhere: said, not fatal (a pack may come later).
      def references(world)
        each("timer") { |t| miss(t, "script", t["script"]) if t["script"] && !get("action_script", t["script"], near: t.area) }
        each("trigger") { |t| Array(t["attach"]).each { |p| place(t, p, world) } } if world
        Schema::KINDS.each do |type|
          each(type) do |d|
            asks(d, d["when"], world)
            [d["do"], d["else"]].each { |l| actions_of(l) { |name, a| named(d, name, a, world) } }
          end
        end
      end

      def named(d, name, a, world)
        case name
        when "script" then miss(d, "script", a["script"]) unless get("action_script", a["script"], near: d.area)
        when "timer" then miss(d, "timer", a["timer"]) unless get("timer", a["timer"], near: d.area)
        when "trigger" then miss(d, "trigger", a["trigger"]) unless get("trigger", a["trigger"], near: d.area)
        when "if" then asks(d, a["if"], world)
        when "quest" then miss(d, "quest", a["quest"]) if world && quests(world).none? { |q| q == a["quest"].to_s || q.end_with?(":#{a['quest']}") }
        when "give", "take", "spawn", "mechanism" then miss(d, "prototype", a[name]) if world && !proto(world, a[name].to_s)
        when "move" then miss(d, "room", a["move"]) if world && !room(world, a["move"].to_s)
        when "door" then way(d, a["door"].to_s, world)
        end
        asks(d, a["when"], world)
      end

      # What a condition names.
      def asks(d, cond, world)
        walk(cond) do |k, v|
          miss(d, "rule", v) if k == "rule" && !get("rule", v, near: d.area)
          q = k == "quest" ? v : (v["quest"] if k == "event" && v.is_a?(Hash))
          miss(d, "quest", q) if q.is_a?(String) && world && !quests(world).include?(q)
        end
      end

      # Quests go by the area they belong to ("town:old_well").
      def quests(world)
        @quests ||= begin
          geo = @geo || world.geography
          keys = (@content_quests || []) + (geo.records["quest"] || {}).keys
          geo.zones.each_value { |z| keys.concat((z.records["quest"] || {}).keys) }
          with_drafts(world).each { |a| keys.concat((a.records["quest"] || {}).keys.map { |k| "#{a.key}:#{k}" }) }
          keys.to_set
        end
      end

      # Where a trigger is: does it exist?
      def place(t, p, world)
        kind, rest = p.split(":", 2)
        case kind
        when "room" then miss(t, "room", rest) unless room(world, rest)
        when "exit" then way(t, rest, world)
        when "area" then miss(t, "area", rest) unless world.areas.key?(rest) || @areas&.any? { |a| a.key == rest }
        when "zone" then miss(t, "zone", rest) unless world.geography.key?(rest)
        when "npc", "item", "vehicle", "mechanism" then miss(t, "prototype", rest) if rest.include?(":") && !proto(world, rest)
        end
      end

      def way(d, text, world)
        return unless world

        id, dir = text.split("/", 2)
        r = room(world, id) or return miss(d, "room", id)
        miss(d, "way", text) unless r.get_exit(Directions.normalize(dir) || dir)
      end

      def miss(d, what, id) = @findings << ["warning", d.origin, "#{d.type} #{d.id}: there is no #{what} #{id}"]

      # Rules that ask for themselves, scripts that run themselves. (They end
      # at a depth of their own in any case; but nobody means to write one.)
      def loops
        loop_in("rule") { |r, out| walk(r["when"]) { |k, v| out << v if k == "rule" } }
        loop_in("action_script") { |s, out| [s["do"], s["else"]].each { |l| actions_of(l) { |n, a| out << a["script"] if n == "script" } } }
      end

      def loop_in(type)
        nexts = all(type).transform_values { |d| [].tap { |l| yield d, l }.filter_map { |id| get(type, id, near: d.area)&.key } }
        said = {}
        nexts.each_key do |start|
          seen = {}
          todo = nexts[start].dup
          while (k = todo.pop)
            break said[start] = true if k == start
            next if seen[k]

            seen[k] = true
            todo.concat(nexts[k] || [])
          end
        end
        said.each_key { |k| (d = all(type)[k]) && @findings << ["error", d.origin, "#{type} #{d.id}: it leads back to itself"] }
      end

      def walk(c, &blk)
        case c
        when Array then c.each { |x| walk(x, &blk) }
        when Hash
          c.each do |k, v|
            blk.call(k.to_s, v)
            walk(v, &blk) if %w[all any not target subject actor item].include?(k.to_s)
          end
        end
      end

      def actions_of(list, &blk)
        Array(list).each do |a|
          next unless a.is_a?(Hash)

          name = Actions.verb(a, @custom) or next
          blk.call(name, a)
          %w[then else].each { |k| actions_of(a[k], &blk) } if name == "if"
          Array(a["choose"]).each { |l| actions_of(l, &blk) } if name == "choose"
        end
      end
    end
  end
end
