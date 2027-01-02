# frozen_string_literal: true

module YamiMUD
  module Exchange
    # Collects what was asked for from the live world:
    #
    #   area:mill             an area with everything in it
    #   room:mill:yard        one room (with its ways)        npc:mill:miller, item:mill:sack   one prototype
    #   zone:north            a zone and the zones in it      zone:north+areas   and their areas
    #   records:quest         every record of a kind          quest:old_well, quest:mill:old_well   one record
    #   pack:combat           a pack's areas and those of its definitions that are data
    #   world                 everything the builders made
    class Exporter
      SINGLE = %w[room npc item object vehicle].freeze

      def initialize(engine)
        @engine = engine
        @world = engine.world
        @content = engine.content
      end

      # Who may take it out: builders their own areas, administrators the rest.
      def self.area_of(selector)
        kind, rest = selector.to_s.split(":", 2)
        return rest if kind == "area"
        return rest.to_s.split(":").first if SINGLE.include?(kind)

        kind != "zone" && kind != "pack" && kind != "records" && rest.to_s.include?(":") ? rest.split(":").first : nil
      end

      def export(selectors, name: nil, description: nil, version: nil)
        raise ValidationError, "what is to be exported? (area:mill, npc:mill:miller, quest:old_well, zone:north, pack:combat, world...)" if Array(selectors).empty?

        @zones = {}
        @areas = {}
        @parts = {}
        @records = {}
        @terrains = {}
        @left_out = []
        Array(selectors).each { |s| add(s.to_s.strip.downcase) }
        content = { "zones" => @zones.values, "terrains" => @terrains, "records" => @records, "areas" => @areas.values, "parts" => @parts.reject { |k, _| @areas.key?(k) }.values }.reject { |_, v| v.empty? }
        raise ValidationError, "there is nothing in it" if content.empty?

        content = JSON.parse(JSON.generate(content), max_nesting: MAX_NESTING)
        { "format" => FORMAT, "schema" => SCHEMA, "name" => (name || Array(selectors).join(", "))[0, 120], "description" => description, "version" => version, "engine" => VERSION,
          "made" => Time.now.utc.iso8601, "game" => @engine.config["game.name"].to_s, "requires" => requires(content), "content" => content, "left_out" => @left_out.empty? ? nil : @left_out.first(500),
          "checksum" => Bundle.checksum(content) }.compact
      end

      private

      def add(sel)
        kind, rest = sel.split(":", 2)
        case kind
        when "world"
          @world.areas.each_value { |a| area(a) unless a.flags.include?("vehicle_interior") || @engine.loader.area_pack(a.key) }
          geography(@world.geography)
        when "area" then area(@world.areas[rest] || missing("area", rest))
        when "zone"
          z, with = rest.to_s.split("+", 2)
          zone(@world.geography[z] || missing("zone", z), areas: with == "areas")
        when "room" then part(rest, "rooms", @world.room(rest) || missing("room", rest))
        when "npc", "item", "object", "vehicle" then part(rest, "prototypes", @world.prototype(rest) || missing("prototype", rest))
        when "records"
          Records.type?(rest) || missing("kind of record", rest)
          all_records(rest)
        when "pack" then pack(rest)
        else
          Records.type?(kind) || missing("kind of content", kind)
          record(kind, rest.to_s)
        end
        Jobs.checkpoint
      end

      def missing(what, name) = raise(ValidationError, "there is no #{what} #{name}")

      def area(a)
        h = a.to_h.except(*Bundle::PRIVATE["area"])
        h["records"] = records_of(a.records)
        @areas[a.key] = h.reject { |_, v| v.nil? || v == [] || v == {} }
      end

      def records_of(all) = all.to_h.select { |t, h| Records.type?(t) && h.is_a?(Hash) && !h.empty? }

      def part(ref, list, thing)
        p = @parts[ref.split(":").first] ||= { "area" => ref.split(":").first, "name" => @world.areas[ref.split(":").first]&.name }
        h = thing.to_h
        p[list] = (p[list] || []).reject { |x| x["id"] == h["id"] } + [h]
      end

      def zone(z, areas: false)
        @zones[z.key] = z.to_h.except(*Bundle::PRIVATE["zone"])
        @world.geography.children(z.key).each { |c| zone(c, areas: areas) unless @zones.key?(c.key) }
        @world.areas.each_value { |a| area(a) if a.parent == z.key } if areas
      end

      def geography(geo)
        geo.zones.each_value { |z| zone(z) }
        geo.terrains.each { |id, t| @terrains[id] = t }
        records_of(geo.records).each { |t, h| (@records[t] ||= {}).merge!(h) }
      end

      def all_records(type)
        geo = @world.geography.records[type]
        (@records[type] ||= {}).merge!(geo) if geo && !geo.empty?
        @world.areas.each_value { |a| (a.records[type] || {}).each_key { |id| area_record(a, type, id) } }
      end

      def record(type, id)
        key, own = id.split(":", 2)
        if own
          a = @world.areas[key] || missing("area", key)
          a.records[type]&.key?(own) || missing(type, id)
          area_record(a, type, own)
        else
          r = @world.geography.records[type]&.[](id)
          r ||= from_pack(@content.get(type.to_sym, id)) || from_systems(type, id) || missing(type, id)
          (@records[type] ||= {})[id] = r
        end
      end

      def area_record(a, type, id)
        p = @parts[a.key] ||= { "area" => a.key, "name" => a.name }
        ((p["records"] ||= {})[type] ||= {})[id] = a.records[type][id]
      end

      # A pack's definitions are code that declares data. What is data goes
      # along as records; what has a block does not, and is listed.
      def pack(name)
        ctx = @engine.loader.loaded[name] || missing("pack", name)
        @engine.loader.area_packs.each { |key, p| area(@world.areas[key]) if p == name && @world.areas[key] }
        @content.kinds.each do |kind|
          @content.all(kind).each do |d|
            next unless d.pack.to_s == name

            next if kind == :terrain && terrain(d)

            r = from_pack(d, quiet: false)
            (@records[kind.to_s] ||= {})[d.id.to_s] = r if r
          end
        end
        system_records(ctx).each { |type, list| (@records[type] ||= {}).merge!(list) }
        @left_out << "pack #{name}: its commands, hooks and other code (#{File.basename(ctx.root)}/pack.rb)"
      end

      # The systems keep what packs declare for them as operations:
      # [kind, :define | :configure | :remove, id, {...}]. The same as records.
      SYSTEMS = { combat_ops: :Combat, gear_ops: :Gear, appearance_ops: :Appearance, companion_ops: :Companions, economy_ops: :Economy, extraction_ops: :Extraction, notes_ops: :Notes, property_ops: :Property,
                  territory_ops: :Territory, warfare_ops: :Warfare, achievement_ops: :Achievements, construction_ops: :Construction, party_ops: :Parties, vehicle_ops: :Vehicles }.freeze
      RPG_TYPES = RPG::Registry::KIND_NAME.merge(policy: "stat_policy", skill_policy: "skill_policy").freeze

      # {combat_ops: {action: "combat_action", ...}, ...}: what a system calls a kind => its record type.
      def self.record_types = (@record_types ||= SYSTEMS.to_h { |ops, mod| [ops, YamiMUD.const_get(mod)::KINDS.transform_values { |v| v[:record] }.freeze] }.merge(rpg_ops: RPG_TYPES).freeze)

      def system_records(ctx, quiet: false)
        out = {}
        named = Exporter.record_types
        named.each do |ops, types|
          ctx.public_send(ops).each do |kind, verb, id, attrs|
            type = types[kind]
            what = "#{type || kind} #{id || 'settings'}"
            next (@left_out << "#{what}: builders have no records of this kind" unless quiet) unless type && Records.type?(type)
            next (@left_out << "#{what}: taking away what another pack defines" unless quiet) if verb == :remove

            id = (id || "default").to_s
            (out[type] ||= {})[id] = ((out[type] || {})[id] || {}).merge(Gear.json_value(attrs, what))
          rescue ValidationError => e
            @left_out << "#{what}: #{e.message[0, 120]}" unless quiet
          end
        end
        checked(out, quiet)
      end

      # Only what a builder could have written the same way.
      def checked(all, quiet)
        all.each do |type, list|
          known = Records.fields(type).keys
          list.select! do |id, data|
            extra = data.keys - known
            list[id] = Records.check(type, data.except(*extra))
            @left_out << "#{type} #{id}: #{extra.join(', ')}" unless extra.empty? || quiet
            true
          rescue ValidationError, NoMethodError, TypeError => e
            @left_out << "#{type} #{id}: #{e.message[0, 120]}" unless quiet
            false
          end
        end
        all.reject { |_, l| l.empty? }
      end

      def from_systems(type, id)
        @engine.loader.loaded.values.reverse.each { |ctx| (r = system_records(ctx, quiet: true).dig(type, id)) && (return r) }
        nil
      end

      # (terrains are kept with the zones, not among the records)
      def terrain(d)
        return false unless d.hooks.empty?

        @terrains[d.id.to_s] = Terrain.check_data(d.id.to_s, Gear.json_value(d.attributes.transform_keys(&:to_s), d.to_s))
        true
      rescue ValidationError
        false
      end

      def from_pack(d, quiet: true)
        return nil if d.nil?

        kind = d.kind.to_s
        return left(quiet, d, "builders have no records of this kind") unless Records.type?(kind)
        return left(quiet, d, "it has code") unless d.hooks.empty?

        fields = Records.fields(kind)
        data = Gear.json_value(d.attributes.transform_keys(&:to_s).slice(*fields.keys), "#{kind} #{d.id}")
        rest = d.attributes.keys.map(&:to_s) - fields.keys
        r = Records.check(kind, data)
        @left_out << "#{kind} #{d.id}: #{rest.join(', ')}" unless rest.empty? || quiet
        r
      rescue ValidationError, NoMethodError, TypeError => e
        left(quiet, d, e.message[0, 120])
      end

      def left(quiet, d, why)
        @left_out << "#{d.kind} #{d.id}: #{why}" unless quiet
        nil
      end

      # What the content needs that is not in it.
      def requires(content)
        mine = Array(content["areas"]).map { |a| a["key"] }
        refs = {}
        packs = {}
        known = content["records"] || {}
        walk(content) do |key, v|
          if (inner = refs_in(v))
            inner.each { |r| refs[r] = true unless mine.include?(r.split(":").first) || part_has?(content, r) }
          elsif ID.ref?(v)
            a = v.split(":").first
            refs[v] = true if !mine.include?(a) && @world.areas.key?(a) && !part_has?(content, v)
          elsif (d = definition(key, v)) && !known.dig(d.kind.to_s, d.id.to_s)
            packs[d.pack.to_s] = true if d.pack
          end
        end
        refs.each_key { |r| (p = @engine.loader.area_pack(r.split(":").first)) && packs[p.to_s] = true }
        (content["records"] || {}).each_key { |t| (d = @content.get(:record_type, t)) && packs[d.pack.to_s] = true }
        { "engine" => ">= #{VERSION}", "packs" => packs.keys.sort, "refs" => refs.keys.sort.first(500) }
      end

      # "collect:mill:sack:2", "exit:mill:yard/north", "npc:mill:miller": what they name.
      def refs_in(text)
        return nil unless text.count(":") > 1 && !text.include?(" ")

        text.split(%r{[:/]}).each_cons(2).filter_map { |a, b| (r = "#{a}:#{b}") if @world.areas.key?(a) && ID.ref?("#{a}:#{b}") && (@world.room(r ||= "#{a}:#{b}") || @world.prototype(r)) }
      end

      def part_has?(content, ref) = Array(content["parts"]).any? { |p| [p["rooms"], p["prototypes"]].any? { |l| Array(l).any? { |x| x["id"] == ref } } }

      def walk(v, key = nil, &blk)
        case v
        when Hash
          v.each do |k, x|
            blk.call(nil, k) if ID.ref?(k)
            walk(x, k, &blk)
          end
        when Array then v.each { |x| walk(x, key, &blk) }
        when String then blk.call(key, v)
        end
      end

      # A definition of a pack that a field names: the field is called after its
      # kind ("terrain": "forest", "behaviors": ["wander"], "damage_type": ...).
      def definition(key, value)
        return nil if key.nil? || value.size > 64

        @kinds ||= @content.kinds.map(&:to_s).group_by { |k| k.split("_").last }.merge(@content.kinds.to_h { |k| [k.to_s, [k.to_s]] }) { |_, a, b| a | b }
        word = key.to_s.sub(/ies\z/, "y").sub(/s\z/, "")
        Array(@kinds[word]).each { |k| (d = @content.get(k.to_sym, value)) && (return d) }
        nil
      end
    end
  end
end
