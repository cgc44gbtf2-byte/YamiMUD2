# frozen_string_literal: true

module YamiMUD
  module Content
    # A part of a pack put into force again while the game runs, the rest of it
    # untouched (1.1.9, docs/CONTENT_PACKS.md#reloading-a-part): "reload <pack> triggers".
    #
    # The pack's files are read as for a whole reload, into a context that
    # nobody uses yet. What the chosen parts would change is listed, checked
    # together with everything that stays, and compared with what is in use.
    # Then the registrations of those parts are exchanged in one step between
    # two events of the game; if anything fails, the old ones are put back.
    class Selective
      # part => what of a pack's context belongs to it.
      #   kinds:    definitions of the content registry
      #   ops:      operations of a system: [the context's list, the system, the kinds of it (nil: all)]
      #   commands, hooks, channels: true
      #   world:    records and prototypes of the pack's world files (Exchange)
      PARTS = {
        "commands" => { commands: true, doc: "commands" },
        "events" => { hooks: true, doc: "what the pack does when something happens (on)" },
        "abilities" => { ops: [[:combat, %i[action]], [:rpg, %i[technique]]], doc: "techniques and combat actions" },
        "proficiencies" => { ops: [[:rpg, %i[statistic category technique trainer profile]]], doc: "proficiencies, their categories, techniques and trainers" },
        "equipment" => { ops: [[:gear, nil]], doc: "kinds of items, slots, materials, recipes, sets, affixes" },
        "effects" => { ops: [[:appearance, nil]], doc: "appearance, effects and transformations" },
        "achievements" => { ops: [[:achievement, nil]], doc: "achievements, titles and leaderboards" },
        "conditions" => { kinds: %i[rule exit_condition movement_rule], doc: "rules and the conditions of ways" },
        "triggers" => { kinds: %i[trigger trigger_action action_script rule], doc: "triggers with their scripts, actions and rules" },
        "timers" => { kinds: %i[timer action_script], doc: "lasting timers and their scripts" },
        "presentation" => { kinds: %i[help_topic help_details help_category presentation_theme message_template combat_narration web_theme web_client score_section message_category],
                            doc: "help, themes, wording and the web client's look" },
        "behaviors" => { kinds: %i[behavior], doc: "what NPCs do by themselves" },
        "npcs" => { world: %w[npc], doc: "NPC prototypes of the pack's areas" },
        "objects" => { world: %w[item vehicle], doc: "object and vehicle prototypes of the pack's areas" },
        "quests" => { world: %w[quest], doc: "quests of the pack's areas" },
        "dialogue" => { world: %w[dialogue], doc: "dialogues of the pack's areas" }
      }.freeze
      SYSTEMS = { rpg: %i[rpg rpg_ops rpg_hooks], gear: %i[gear gear_ops gear_hooks], combat: %i[combat combat_ops combat_hooks], appearance: %i[appearance appearance_ops appearance_hooks],
                  achievement: %i[achievements achievement_ops achievement_hooks] }.freeze
      # What characters have is kept under these: taking one away, or changing
      # what it is, needs more than new definitions.
      KEPT = { "proficiencies" => "what characters have learned", "abilities" => "what characters know" }.freeze

      # changes: [[part, "added" | "changed" | "removed", "kind id"]]; problems stop
      # it, warnings don't. ctx: what would be in force.
      Plan = Struct.new(:pack, :parts, :changes, :problems, :warnings, :ctx, :old, :world, keyword_init: true) do
        def ok? = problems.empty?

        def to_h
          { "pack" => pack, "parts" => parts, "changes" => changes.map { |p, how, what| { "part" => p, "how" => how, "what" => what } }, "problems" => problems, "warnings" => warnings, "ok" => ok?,
            "world" => world&.to_h }.compact
        end
      end

      def initialize(engine)
        @engine = engine
        @loader = engine.loader
      end

      def self.parts!(words)
        list = Array(words).map { |w| w.to_s.downcase }
        bad = list - PARTS.keys
        raise ContentError, "#{bad.join(', ')} cannot be reloaded by itself. What can: #{PARTS.keys.join(', ')}. For anything else reload the whole pack, or use a hot reboot." unless bad.empty?

        list.uniq
      end

      # Reads the files and says what would change. Registers nothing.
      def plan(name, parts, by: nil)
        parts = self.class.parts!(parts)
        old = @loader.loaded[name] or raise ContentError, "content pack #{name} is not loaded"
        p = Plan.new(pack: name, parts: parts, changes: [], problems: [], warnings: [], old: old)
        fresh = @loader.stage(name)
        p.ctx = mix(old, fresh, parts)
        begin
          @loader.validate!(p.ctx)
        rescue ContentError => e
          p.problems.concat(e.message.lines.drop(1).map(&:strip).reject(&:empty?))
          p.problems << e.message if p.problems.empty?
        end
        compare(p)
        compatible(p)
        world(p, fresh, by)
        p
      rescue ContentError, ValidationError => e
        raise ContentError, e.message
      end

      # Exchanges the registrations. Raises ContentError, with the old ones in
      # force, if anything of it fails.
      def apply!(plan)
        raise ContentError, "#{plan.pack} (#{plan.parts.join(', ')}) cannot be reloaded:\n  #{plan.problems.join("\n  ")}" unless plan.ok?
        raise ContentError, "the pack was reloaded since this was looked at; look again" unless @loader.loaded[plan.pack].equal?(plan.old)

        begin
          swap(plan.pack, plan.ctx, plan.parts)
          @loader.loaded[plan.pack] = plan.ctx
        rescue StandardError, ScriptError => e
          begin
            swap(plan.pack, plan.old, plan.parts)
            @loader.loaded[plan.pack] = plan.old
          rescue StandardError, ScriptError => restore
            Log.exception(restore, "putting back #{plan.parts.join(', ')} of #{plan.pack}")
          end
          raise ContentError, "#{plan.parts.join(', ')} of #{plan.pack} could not be put into force (#{e.class.name.split('::').last}: #{e.message}); the previous ones are back"
        end
        @engine.events.publish(:content_reloaded, pack: plan.pack, parts: plan.parts)
        plan
      end

      private

      def kinds_of(parts) = parts.flat_map { |x| PARTS[x][:kinds] || [] }.uniq
      def any?(parts, what) = parts.any? { |x| PARTS[x][what] }

      # {system => kinds (nil: all)}
      def systems_of(parts)
        parts.flat_map { |x| PARTS[x][:ops] || [] }.each_with_object({}) { |(s, k), h| h[s] = h.key?(s) ? (h[s] && k ? h[s] | k : nil) : k }
      end

      # The pack as it is, with the chosen parts as the files have them now.
      def mix(old, fresh, parts)
        out = old.clone(freeze: false)
        set = ->(iv, v) { out.instance_variable_set(iv, v) }
        kinds = kinds_of(parts)
        set.(:@definitions, old.definitions.reject { |d| kinds.include?(d.kind) } + fresh.definitions.select { |d| kinds.include?(d.kind) })
        set.(:@commands, fresh.commands) if any?(parts, :commands)
        set.(:@hooks, fresh.hooks) if any?(parts, :hooks)
        systems_of(parts).each do |sys, only|
          _, ops, hooks = SYSTEMS[sys]
          new = only ? old.public_send(ops).reject { |o| only.include?(o[0]) } + fresh.public_send(ops).select { |o| only.include?(o[0]) } : fresh.public_send(ops)
          set.(:"@#{ops}", new)
          set.(:"@#{hooks}", fresh.public_send(hooks)) unless only # (formulas and the like of a system come with the whole of it)
        end
        out
      end

      # -- what is different ----------------------------------------------------------------------------

      def compare(p)
        p.parts.each do |part|
          spec = PARTS[part]
          diff(p, part, table(p.old, spec), table(p.ctx, spec))
          next unless spec[:hooks]

          a = p.old.hooks.size
          b = p.ctx.hooks.size
          p.changes << [part, "changed", "#{b} handler#{'s' unless b == 1} (#{a} before)"]
        end
      end

      def table(ctx, spec)
        out = {}
        (spec[:kinds] || []).each { |k| ctx.definitions.each { |d| out["#{k} #{d.id}"] = [d.attributes, d.hooks.keys, code(d.hooks.values)] if d.kind == k } }
        ctx.commands.each { |n, o, b| out["command #{n}"] = [o, code([b])] } if spec[:commands]
        (spec[:ops] || []).each do |sys, only|
          names = Exchange::Exporter.record_types[SYSTEMS[sys][1]]
          ctx.public_send(SYSTEMS[sys][1]).each { |k, verb, id, attrs| (out["#{names[k] || k} #{id || 'settings'}"] ||= []) << [verb, attrs] if only.nil? || only.include?(k) }
        end
        out
      end

      # (two readings of a file give different procs: they are the same if they
      # stand at the same place in a file that has not changed since)
      def code(procs) = procs.map { |b| b.respond_to?(:source_location) && b.source_location ? [b.source_location, source(b.source_location[0])] : nil }
      def source(file) = (@sources ||= {})[file] ||= (Digest::SHA256.file(file).hexdigest[0, 16] rescue nil) # rubocop:disable Style/RescueModifier

      def diff(p, part, old, new)
        (new.keys - old.keys).each { |k| p.changes << [part, "added", k] }
        (old.keys - new.keys).each { |k| p.changes << [part, "removed", k] }
        (old.keys & new.keys).each { |k| p.changes << [part, "changed", k] if comparable(old[k]) != comparable(new[k]) }
      end

      def comparable(v) = Marshal.load(Marshal.dump(v)).inspect rescue v.inspect.gsub(/0x\h+/, "0x") # rubocop:disable Style/RescueModifier

      # -- is it safe? ----------------------------------------------------------------------------------

      def compatible(p)
        p.changes.select { |_, how, _| how == "removed" }.each do |part, _, what|
          kind, id = what.split(" ", 2)
          if (kept = KEPT[part]) && %w[statistic skill_technique].include?(kind)
            p.problems << "#{what} would go, and with it #{kept}. Keep it (hidden: true), rename it, or reload the whole pack or reboot on purpose."
            next
          end
          users = Dependencies.new(@engine).users(kind, id, without: p.pack).first(5)
          p.warnings << "#{what} goes, and is still named by #{users.join(', ')}" unless users.empty?
        end
        p.changes.select { |part, how, what| how == "changed" && part == "proficiencies" && what.start_with?("statistic ") }.each do |_, _, what|
          id = what.split(" ", 2).last
          a = attrs_of(p.old.rpg_ops, :statistic, id)
          b = attrs_of(p.ctx.rpg_ops, :statistic, id)
          %i[scope type].each { |k| p.problems << "#{what} would change its #{k}: characters' values would not fit. That takes a migration and a hot reboot." if a[k] != b[k] }
        end
      end

      def attrs_of(ops, kind, id) = ops.select { |k, _, i, _| k == kind && i.to_s == id }.reduce({}) { |h, o| h.merge(o[3].to_h.transform_keys(&:to_sym)) }

      # -- the pack's areas -----------------------------------------------------------------------------

      # Prototypes, quests and dialogues are in the pack's area files. Builders
      # may have changed the live ones: they are taken in as an import, which
      # shows the differences first and can be taken back.
      def world(p, fresh, by)
        want = p.parts.flat_map { |x| PARTS[x][:world] || [] }
        return if want.empty?

        parts = Dir.glob(File.join(fresh.root, "world", "*.json")).sort.filter_map do |file|
          doc = JSON.parse(File.read(file, encoding: "UTF-8"), max_nesting: Exchange::MAX_NESTING)
          next unless @engine.world.areas.key?(doc["key"])

          part = { "area" => doc["key"], "prototypes" => Array(doc["prototypes"]).select { |x| want.include?(x["kind"]) }, "records" => (doc["records"] || {}).slice(*want) }.reject { |_, v| v.empty? }
          part if part.size > 1
        rescue JSON::ParserError => e
          p.problems << "#{File.basename(file)}: #{e.message[0, 120]}"
          nil
        end
        if parts.empty?
          p.warnings << "the pack has no areas with #{want.join(', ')} here"
          return
        end
        doc = { "format" => Exchange::FORMAT, "schema" => Exchange::SCHEMA, "name" => "#{p.parts.join(', ')} of #{p.pack}", "content" => { "parts" => parts } }
        p.world = Exchange::Importer.new(@engine).plan(doc, on_conflict: "replace", by: by)
        p.problems.concat(p.world.errors)
      end

      # -- exchanging -----------------------------------------------------------------------------------

      def swap(name, ctx, parts)
        owner = @loader.owner_for(name)
        kinds = kinds_of(parts)
        unless kinds.empty?
          @engine.content.remove_pack(name, kinds: kinds)
          ctx.definitions.each do |d|
            next unless kinds.include?(d.kind)

            d.finalize! unless d.frozen?
            @engine.content.add(d)
          end
        end
        if any?(parts, :commands)
          @engine.commands.unregister_owner(owner)
          ctx.commands.each { |cname, opts, block| @engine.commands.register(cname, owner: owner, **opts, &block) }
        end
        if any?(parts, :hooks)
          @engine.events.unsubscribe_owner(owner)
          ctx.hooks.each { |event, priority, block| @engine.events.subscribe(event, priority: priority, owner: owner, transactional: true, &block) }
        end
        systems_of(parts).each_key do |sys|
          acc, ops, hooks = SYSTEMS[sys]
          @engine.public_send(acc).pack_loaded(name, ctx.public_send(ops), ctx.public_send(hooks))
        end
        Faults.check!(:loader_apply, pack: name)
        @engine.content_changed
        @engine.behavior_runner.reattach_all if kinds.include?(:behavior)
      end
    end

    # Who names a definition: for what is taken away, and for whoever wants to
    # know what hangs on what ('content uses damage_type:fire').
    class Dependencies
      def initialize(engine)
        @engine = engine
      end

      # ["item armory:steel_sword", "recipe steel_sword (pack equipment)", ...]
      def users(kind, id, without: nil, limit: 200)
        words = names_of(kind)
        out = []
        each_data(without) do |who, data|
          next unless names?(data, words, id.to_s, ref: ID.ref?(id.to_s))

          out << who
          break if out.size >= limit
        end
        out.uniq
      end

      # What one thing names itself: [["damage_type", "fire"], ...].
      def uses(who_kind, id)
        found = nil
        each_data(nil) { |who, data| found = data if who == "#{who_kind} #{id}" || who.start_with?("#{who_kind} #{id} (") }
        return [] unless found

        out = []
        walk(found) do |key, v|
          kinds_for(key).each { |k| out << [k, v] if known?(k, v) }
          out << ["area", v] if ID.ref?(v) && @engine.world.areas.key?(v.split(":").first)
        end
        out.uniq
      end

      private

      # A field is called after the kind it names: "damage_type", "materials".
      def names_of(kind)
        k = kind.to_s
        short = k.split("_").last
        [k, "#{k}s", short, "#{short}s", k.sub(/y\z/, "ies"), short.sub(/y\z/, "ies")].uniq
      end

      def kinds_for(key)
        @by_word ||= Records.types.keys.each_with_object(Hash.new { |h, x| h[x] = [] }) { |k, h| names_of(k).each { |w| h[w] |= [k] } }
        @by_word.fetch(key.to_s, [])
      end

      def known?(kind, id)
        @known ||= {}
        list = (@known[kind] ||= declared(kind))
        list.key?(id)
      end

      def declared(kind)
        out = {}
        @engine.loader.loaded.each_value { |ctx| Exchange::Exporter.new(@engine).send(:system_records, ctx, quiet: true).fetch(kind, {}).each_key { |id| out[id] = true } }
        @engine.content.all(kind).each { |d| out[d.id.to_s] = true }
        (@engine.world.geography.records[kind] || {}).each_key { |id| out[id] = true }
        out
      end

      def names?(data, words, id, ref:)
        hit = false
        walk(data) { |key, v| hit ||= v == id && (ref || words.include?(key.to_s)) }
        hit
      end

      def walk(v, key = nil, &blk)
        case v
        when Hash
          v.each do |k, x|
            blk.call(key, k.to_s) # ({"fire": 10} under "damage")
            walk(x, k, &blk)
          end
        when Array then v.each { |x| walk(x, key, &blk) }
        when String, Symbol then blk.call(key, v.to_s)
        end
      end

      def each_data(without)
        world = @engine.world
        world.areas.each_value do |a|
          a.prototypes.each_value { |x| yield "#{x.kind} #{x.id}", x.data }
          a.rooms.each_value { |r| yield "room #{r.id}", r.to_h.except("contents") }
          a.records.each { |type, h| h.each { |id, r| yield "#{type} #{a.key}:#{id}", r } }
        end
        world.geography.records.each { |type, h| h.each { |id, r| yield "#{type} #{id}", r } if h.is_a?(Hash) }
        world.geography.zones.each_value { |z| z.records.each { |type, h| h.each { |id, r| yield "#{type} #{z.key}:#{id}", r } } }
        @engine.loader.loaded.each do |name, ctx|
          next if name == without

          ctx.definitions.each { |d| yield "#{d.kind} #{d.id} (pack #{name})", d.attributes }
          Exchange::Exporter.record_types.each do |ops, names|
            ctx.public_send(ops).each { |kind, _verb, id, attrs| yield "#{names[kind] || kind} #{id} (pack #{name})", attrs if id }
          end
        end
      end
    end
  end
end
