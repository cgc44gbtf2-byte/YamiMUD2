# frozen_string_literal: true

module YamiMUD
  module Gear
    # Requirements and conditions as data (never Ruby from builders):
    #
    #   {"stat": "strength", "min": 20}                      effective value (of: natural)
    #   {"rank": "strength", "min": "Adept"}                 a rank or a rank index
    #   {"resource": "energy", "max_at_least": 50}           resource capacity (or min: current value)
    #   {"flag": "veteran"}  {"prop": {"title": "knight"}}   entity flags and properties
    #   {"faction": "guild", "min": 100}                     reputation (standing)
    #   {"quest": "dragon", "state": "completed"}            completed | active
    #   {"permission": "build"}                              the player's role allows it
    #   {"terrain": "forest"} {"indoors": true} {"room_flag": "forge"} {"time": "8-18"}
    #   {"condition": "blessed"}                             a content pack's regen/requirement condition
    #   {"all": [...]} {"any": [...]} {"not": {...}}
    #
    # Any other key is an extension point: a content pack's
    # requirement_type(:race) { |entity, value, spec, api| ... } decides it
    # (races, classes, traits, skills, levels, transformations, later). With
    # no handler the condition is not met, and says so.
    module Conditions
      MAX_DEPTH = 8

      # The condition itself is at fault (nested without end, a rule that is
      # not there): then it does not hold, whatever `not` or `any` is around it.
      class Broken < StandardError; end

      module_function

      # [met, reason] for an entity (or nil entity: only place conditions).
      def check(engine, entity, cond, depth = 0, room: nil)
        return [true, nil] if cond.nil? || cond == true || (cond.respond_to?(:empty?) && cond.empty?)
        return [false, "never"] if cond == false
        raise Broken, "conditions nested too deeply" if depth > MAX_DEPTH
        return check(engine, entity, { "all" => cond }, depth, room: room) if cond.is_a?(Array)
        return [false, "bad condition"] unless cond.is_a?(Hash)

        room ||= entity.respond_to?(:room) ? entity.room : nil
        cond.each do |key, val|
          ok, why = one(engine, entity, key.to_s, val, cond, depth, room)
          return [false, why] unless ok
        end
        [true, nil]
      rescue Broken => e
        raise if depth.positive?

        [false, e.message]
      end

      def met?(engine, entity, cond, room: nil) = check(engine, entity, cond, room: room)[0]

      # A faction by its name, never its id: the faction's own name
      # where the engine knows it, else the id in words ("iron league").
      def faction_name(engine, id)
        f = engine&.gameplay&.factions&.get(id.to_s) rescue nil # rubocop:disable Style/RescueModifier
        name = f.respond_to?(:name) ? f.name : (f.is_a?(Hash) ? f["name"] : nil)
        name.to_s.empty? ? id.to_s.tr("_", " ") : name.to_s
      end

      MODIFIER_KEYS = %w[min max of max_at_least state].freeze

      # Does it only say more about another key beside it? ("room" does, of a mechanism.)
      def modifier?(key, cond) = MODIFIER_KEYS.include?(key) || (key == "room" && (cond.key?("mechanism") || cond.key?(:mechanism)))

      def one(engine, entity, key, val, cond, depth, room)
        return [true, nil] if modifier?(key, cond)

        rpg = engine.rpg
        case key
        when "all"
          Array(val).each do |c|
            ok, why = check(engine, entity, c, depth + 1, room: room)
            return [false, why] unless ok
          end
          [true, nil]
        when "any"
          reasons = Array(val).map do |c|
            ok, why = check(engine, entity, c, depth + 1, room: room)
            return [true, nil] if ok

            why
          end
          [false, "one of: #{reasons.compact.join('; or ')}"]
        when "not"
          ok, = check(engine, entity, val, depth + 1, room: room)
          ok ? [false, "not #{describe(val)}"] : [true, nil]
        when "stat"
          return [false, "statistics are not enabled"] unless rpg.enabled?

          kind = cond["of"].to_s == "natural" ? :natural : :effective
          stat = rpg.defs.find(val) # (remembered: no search, and no exception for an unknown one)
          v = stat && YamiMUD.best_effort("condition: stat") { rpg.value(entity, stat.id, kind) }
          name = stat&.name || val
          return [false, "#{name}: none"] if v.nil?
          return [false, "#{name} #{cond['min']} (you have #{fmt(v)})"] if cond["min"] && v < cond["min"].to_f
          return [false, "#{name} at most #{cond['max']} (you have #{fmt(v)})"] if cond["max"] && v > cond["max"].to_f

          [true, nil]
        when "rank"
          return [false, "statistics are not enabled"] unless rpg.enabled?

          stat = rpg.defs.find(val) or return [false, "unknown statistic #{val}"]
          r = rpg.rank(entity, stat.id, cond["of"].to_s == "natural" ? :natural : :effective)
          have = rpg.rank_index(stat.id, r)
          want = cond["min"].is_a?(Integer) ? cond["min"] : rpg.rank_index(stat.id, cond["min"].to_s)
          have >= want ? [true, nil] : [false, "#{stat.name} rank #{cond['min']} (you are #{r || 'unranked'})"]
        when "resource"
          return [false, "resources are not enabled"] unless rpg.resources?

          if cond["max_at_least"]
            m = YamiMUD.best_effort("condition: resource capacity") { rpg.resource_max(entity, val) }
            return [false, "#{val} capacity #{cond['max_at_least']}"] unless m && m >= cond["max_at_least"].to_f
          end
          if cond["min"]
            v = YamiMUD.best_effort("condition: resource") { rpg.resource_value(entity, val) }
            return [false, "#{val} #{cond['min']}"] unless v && v >= cond["min"].to_f
          end
          [true, nil]
        when "flag"
          entity&.flag?(val.to_s) ? [true, nil] : [false, "being #{val.to_s.tr('_', ' ')}"]
        when "prop"
          return [false, "bad prop condition"] unless val.is_a?(Hash)

          val.all? { |k, v| entity && entity[k.to_s] == v } ? [true, nil] : [false, "#{val.keys.join(', ')}"]
        when "faction", "reputation"
          s = entity.respond_to?(:standing) ? entity.standing(val) : 0
          min = (cond["min"] || 1).to_i
          s >= min ? [true, nil] : [false, "standing #{min} with #{faction_name(engine, val)}"]
        when "quest"
          log = entity.respond_to?(:quest_log) ? entity.quest_log : { "active" => {}, "completed" => {} }
          state = (cond["state"] || "completed").to_s
          (log[state] || {}).key?(val.to_s) ? [true, nil] : [false, "quest #{val} #{state}"]
        when "skill" # {"skill": "swordsmanship", "min": 300} | {"skill": {"swordsmanship": 300, "archery": "Adept"}}
          return [false, "skills are not enabled"] unless rpg.enabled? && rpg.respond_to?(:skills?) && rpg.skills?

          want = val.is_a?(Hash) ? val : { val.to_s => cond["min"] || 0 }
          want.each do |sid, min|
            st = rpg.defs.find_skill(sid) or return [false, "#{sid} (no such skill)"]
            v = rpg.skill_value(entity, st.id)
            need = rpg.skill_at(st, min || 0)
            return [false, v ? "#{st.name} #{min} (you have #{fmt(v)})" : st.name] if v.nil? || v + 1e-9 < need
          end
          [true, nil]
        when "knows" # a technique learned: {"knows": "quick_slash"} or a list (all of them)
          return [false, "skills are not enabled"] unless rpg.enabled? && rpg.respond_to?(:skills?) && rpg.skills?

          missing = Array(val).map(&:to_s).reject { |t| rpg.technique_known?(entity, t) }
          missing.empty? ? [true, nil] : [false, missing.map { |t| rpg.defs.technique(t)&.name || t }.join(", ")]
        when "wielding" # worn, working equipment of a weapon class, category or tag: {"wielding": "sword"} or a list (any)
          g = engine.gear
          return [false, "equipment is not enabled"] unless g.enabled? && Gear.holder?(entity)

          want = Array(val).map(&:to_s)
          ok = (g.state(entity).active || []).any? do |i|
            v = g.view(i)
            want.include?(v.weapon&.[]("class").to_s) || !(want & v.categories).empty? || !(want & v.tags).empty?
          end
          ok ? [true, nil] : [false, "#{want.join(' or ')} in hand"]
        when "achievement" # {"achievement": "dragonslayer"}
          ach = engine.respond_to?(:achievements) ? engine.achievements : nil
          ok = ach&.enabled? && YamiMUD.best_effort("condition: achievement") { ach.earned?(entity, val.to_s) }
          ok ? [true, nil] : [false, "the achievement #{ach&.defs&.achievement(val.to_s)&.name || val}"]
        when "permission"
          role = entity.is_a?(Character) && engine.world.role_of ? engine.world.role_of.call(entity) : nil
          Permissions.allowed?(role || "player", val) ? [true, nil] : [false, "permission to #{val}"]
        when "terrain"
          t = room && engine.world.terrain_of(room)&.id
          Array(val).map(&:to_s).include?(t.to_s) ? [true, nil] : [false, "#{Array(val).join(' or ')} terrain"]
        when "indoors"
          ind = room ? engine.world.env(room)["indoors"] == true : false
          ind == (val != false) ? [true, nil] : [false, val == false ? "outdoors" : "indoors"]
        when "room_flag"
          room&.flag?(val.to_s) ? [true, nil] : [false, "a place that is #{val}"]
        when "time"
          env = engine.environment
          !env || !room || env.time_matches?(room, val.to_s) ? [true, nil] : [false, "the time #{val}"]
        when "condition"
          hook = engine.gear.conditions[val.to_s] || engine.rpg.conditions[val.to_s]
          return [false, "#{val} (no such condition)"] unless hook

          ok = engine.rpg.guarded("condition #{val}") { hook.call(entity, engine.api) }
          ok ? [true, nil] : [false, val.to_s.tr("_", " ")]
        else
          # (named rules, comparisons, places, companions, vehicles...: Logic::Checks)
          known = Logic::Checks.one(engine, entity, key, val, cond, depth, room)
          return known if known

          # (where one is and what one can do there: Environs::Links)
          known = engine.respond_to?(:environs) && engine.environs.condition(entity, key, val, room)
          return known if known

          hook = engine.gear.requirement_types[key]
          return [false, "#{key} #{val} (not available in this game yet)"] unless hook

          r = engine.rpg.guarded("requirement #{key}") { hook.call(entity, val, cond, engine.api) }
          case r
          when true then [true, nil]
          when String then [false, r]
          else [false, "#{key} #{val}"]
          end
        end
      end

      # Keys of Gear::Conditions itself => [what goes with it, what it asks].
      KEYS = {
        "all" => [:list, "every one of these"], "any" => [:list, "at least one of these"], "not" => [:cond, "this does not hold"],
        "stat" => [:text, "a statistic (min, max; of: natural)"], "rank" => [:text, "a statistic's rank (min)"],
        "resource" => [:text, "a resource (min: now; max_at_least: capacity)"], "flag" => [:text, "has a flag"], "prop" => [:hash, "has properties with these values"],
        "faction" => [:text, "standing with a faction (min)"], "reputation" => [:text, "the same as faction"], "quest" => [:text, "a quest (state: completed or active)"],
        "skill" => [:any, "a proficiency (min)"], "knows" => [:any, "a technique learned"], "wielding" => [:any, "a kind of weapon in hand"],
        "achievement" => [:text, "an achievement"], "permission" => [:text, "their role allows it"], "terrain" => [:any, "the terrain there"],
        "indoors" => [:bool, "indoors, or outdoors with false"], "room_flag" => [:text, "a flag of the room"], "time" => [:text, "the time there (8-18, night)"],
        "condition" => [:text, "a condition that a content pack defines"]
      }.freeze

      # Every key with its explanation: for the Studio and the documents.
      def keys(engine = nil)
        out = KEYS.transform_values { |_, d| d }.merge(Logic::Checks::KEYS.transform_values { |_, d| d }).merge(Environs::Links::KEYS.to_h { |k| [k, "what the place or their body is like (docs/ENVIRONMENTS.md)"] })
        engine ? out.merge((engine.gear.requirement_types || {}).keys.to_h { |k| [k.to_s, "defined by a content pack"] }) : out
      end

      # Keys that nobody knows, at any depth: a condition with one never holds.
      # known: of keys(engine).
      def unknown(cond, known)
        case cond
        when Array then cond.flat_map { |c| unknown(c, known) }
        when Hash
          cond.flat_map do |k, v|
            next [] if modifier?(k.to_s, cond)
            next [k.to_s] unless known.key?(k.to_s)

            %w[all any not target subject actor item].include?(k.to_s) ? unknown(v, known) : []
          end
        else []
        end.uniq
      end

      # A place, a person or a moment has one of these at a time.
      SINGLE = %w[weather season phase terrain time].freeze

      # Parts that can never hold together, as texts (1.1.9): what somebody
      # asks for and forbids, a minimum above a maximum, two seasons at once.
      # Only what is plain from the condition itself.
      def conflicts(cond)
        case cond
        when Array then conflicts("all" => cond)
        when Hash
          parts = together(cond)
          out = []
          yes = parts.reject { |p| p.key?("not") }
          parts.each { |p| out << "#{describe(p['not'])} is asked for and ruled out" if p.key?("not") && yes.include?(p["not"]) }
          out.concat(bounds(yes))
          yes.select { |p| p.size == 1 && SINGLE.include?(p.keys[0]) }.group_by { |p| p.keys[0] }.each do |key, list|
            sets = list.map { |p| Array(p[key]).map(&:to_s) }
            out << "#{key} cannot be #{sets.map { |s| s.join(' or ') }.uniq.join(' and ')} at once" if key != "time" && sets.reduce(:&).empty?
          end
          Array(cond["any"]).each { |c| out.concat(conflicts(c)) }
          parts.each { |p| %w[any not target subject actor item].each { |k| out.concat(k == "any" ? Array(p[k]).flat_map { |c| conflicts(c) } : conflicts(p[k])) if p.key?(k) && !p.equal?(cond) } }
          out.uniq
        else []
        end
      end

      # Everything that has to hold at the same time, each key by itself.
      def together(cond)
        return cond.flat_map { |c| together(c) } if cond.is_a?(Array)
        return [] unless cond.is_a?(Hash)

        c = cond.transform_keys(&:to_s)
        mods, main = c.partition { |k, _| modifier?(k, c) }.map(&:to_h)
        main.flat_map { |k, v| k == "all" ? together(v) : [{ k => v }.merge(mods)] }
      end

      # {"stat": "strength", "min": 30, "max": 20}, and compare with bounds that no number meets.
      def bounds(parts)
        low = Hash.new(-Float::INFINITY)
        high = Hash.new(Float::INFINITY)
        parts.each do |p|
          if (v = p["compare"]).is_a?(Array) && v[0].is_a?(String) && v[2].is_a?(Numeric)
            low[v[0]] = [low[v[0]], v[2]].max if %w[> >= = ==].include?(v[1])
            high[v[0]] = [high[v[0]], v[2]].min if %w[< <= = ==].include?(v[1])
          elsif (k = %w[stat resource rank].find { |x| p[x].is_a?(String) }) && (p["min"].is_a?(Numeric) || p["max"].is_a?(Numeric))
            name = "#{k}.#{p[k]}#{".#{p['of']}" if p['of']}"
            low[name] = [low[name], p["min"]].max if p["min"].is_a?(Numeric)
            high[name] = [high[name], p["max"]].min if p["max"].is_a?(Numeric)
          end
        end
        (low.keys & high.keys).select { |k| low[k] > high[k] }.map { |k| "#{k.tr('.', ' ')} cannot be #{fmt(low[k])} or more and #{fmt(high[k])} or less" }
      end

      # A condition as somebody wrote it: is it one? Raises ValidationError and
      # says where it is not. Only the form: what it names may come later.
      def validate!(cond, what = "condition", depth = 0)
        return true if cond.nil? || cond == true || cond == false
        raise ValidationError, "#{what}: nested too deeply (at most #{MAX_DEPTH})" if depth > MAX_DEPTH
        return cond.each_with_index { |c, i| validate!(c, "#{what}[#{i + 1}]", depth + 1) } && true if cond.is_a?(Array)
        raise ValidationError, "#{what}: a condition is an object, like {\"flag\": \"member\"}" unless cond.is_a?(Hash)

        main = cond.keys.map(&:to_s).reject { |k| modifier?(k, cond) }
        raise ValidationError, "#{what}: #{cond.keys.join(', ')} alone asks nothing" if main.empty? && !cond.empty?

        cond.each do |key, v|
          at = "#{what} (#{key})"
          kind = (KEYS[key.to_s] || Logic::Checks::KEYS[key.to_s] || next)[0]
          case kind
          when :list
            raise ValidationError, "#{at}: a list of conditions" unless v.is_a?(Array) && !v.empty?

            v.each_with_index { |c, i| validate!(c, "#{what}.#{key}[#{i + 1}]", depth + 1) }
          when :cond then validate!(v, "#{what}.#{key}", depth + 1)
          when :compare then Logic::Checks.valid_compare!(v, at)
          when :hash, :numbers then raise ValidationError, "#{at}: an object" unless v.is_a?(Hash) && !v.empty?
          when :number then raise ValidationError, "#{at}: a number" unless v.is_a?(Numeric)
          when :bool then raise ValidationError, "#{at}: true or false" unless [true, false].include?(v)
          when :text then raise ValidationError, "#{at}: a name" unless (v.is_a?(String) || v.is_a?(Symbol)) && !v.to_s.empty?
          end
        end
        true
      end

      # Every part of a condition with whether it holds and why: what the
      # Studio shows, and 'trigger why'. Nothing is changed by asking.
      # [{"text", "met", "why", "parts"}]
      def explain(engine, entity, cond, room: nil, depth: 0)
        return [] if cond.nil? || depth > MAX_DEPTH
        return [{ "text" => cond ? "always" : "never", "met" => cond }] if cond == true || cond == false
        return cond.flat_map { |c| explain(engine, entity, c, room: room, depth: depth + 1) } if cond.is_a?(Array)

        mods, main = cond.partition { |k, _| modifier?(k.to_s, cond) }.map(&:to_h)
        main.map do |k, v|
          one = { k => v }.merge(mods)
          ok, why = check(engine, entity, one, room: room)
          row = { "text" => describe(one), "key" => k.to_s, "met" => ok ? true : false }
          row["why"] = ANSI.strip(why.to_s) unless ok || why.nil?
          row["parts"] = v.flat_map { |c| explain(engine, entity, c, room: room, depth: depth + 1) } if %w[all any].include?(k.to_s) && v.is_a?(Array)
          row["parts"] = explain(engine, entity, v, room: room, depth: depth + 1) if k.to_s == "not"
          if k.to_s == "rule" && (r = engine.logic.rule(v))
            row["parts"] = explain(engine, entity, r["when"], room: room, depth: depth + 1)
          end
          row
        end
      end

      def fmt(v) = v.to_f == v.to_f.round ? v.to_f.round.to_s : v.to_f.round(2).to_s

      # Words for a condition (players see these as requirements).
      def describe(cond)
        case cond
        when nil, true then "nothing"
        when false then "never"
        when Array then cond.map { |c| describe(c) }.join(", ")
        when Hash
          cond.map do |k, v|
            case k
            when "all" then Array(v).map { |c| describe(c) }.join(" and ")
            when "any" then "(#{Array(v).map { |c| describe(c) }.join(' or ')})"
            when "not" then "not #{describe(v)}"
            when "stat" then "#{v} #{"#{cond['of']} " if cond['of']}#{cond['min'] ? "#{cond['min']}+" : ''}#{cond['max'] ? " at most #{cond['max']}" : ''}".strip
            when "rank" then "#{v} rank #{cond['min']}"
            when "resource" then "#{v}#{" capacity #{cond['max_at_least']}" if cond['max_at_least']}#{" #{cond['min']}" if cond['min']}"
            when "faction", "reputation" then "standing #{cond['min'] || 1} with #{faction_name(nil, v)}"
            when "quest" then "quest #{v} #{cond['state'] || 'completed'}"
            when "achievement" then "the achievement #{v}"
            when "skill" then v.is_a?(Hash) ? v.map { |a, b| "#{a} #{b}" }.join(", ") : "#{v}#{" #{cond['min']}" if cond['min']}"
            when "knows" then "knowing #{Array(v).join(', ')}"
            when "wielding" then "#{Array(v).join(' or ')} in hand"
            when ->(m) { modifier?(m, cond) } then nil
            when *Logic::Checks::KEYS.keys then Logic::Checks.describe(k.to_s, v, cond)
            else "#{k} #{v.is_a?(Hash) ? v.map { |a, b| "#{a}=#{b}" }.join(',') : v}"
            end
          end.compact.join(", ")
        else cond.to_s
        end
      end
    end
  end
end
