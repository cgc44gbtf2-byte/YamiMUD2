# frozen_string_literal: true

module YamiMUD
  module Logic
    # What conditions can ask besides what Gear::Conditions has itself. It asks
    # here for the keys it does not know, so all of this holds wherever the
    # engine takes a condition: recipes, techniques, quests' services, doors,
    # territories, triggers.
    #
    #   true, false                              {"always": true}
    #   {"rule": "trusted_guest"}                a named rule (its own words when it fails)
    #   {"compare": ["stat.agility", ">=", 20]}  values (Logic::Values) and = != < <= > >= in not_in has
    #   {"has": "town:lamp", "min": 2}           carries it; {"wearing": "town:badge"} wears it
    #   {"money": {"crowns": 50}}
    #   {"in": "area:town"}                      room:, area:, zone:, territory:, property: (or a list: any)
    #   {"title": "pathfinder"}
    #   {"companion": true}                      {"companion": {"template": "wolf", "bond": 50, "here": true}}
    #   {"vehicle": {"kind": "boat", "powered": true, "condition": 50}}   what they are aboard
    #   {"property": "enter"}                    may they, here ({"perm":, "room":})
    #   {"territory": "mine"}                    mine, allied, held, unclaimed, or a territory's id
    #   {"mechanism": "mill:lever", "state": "on"}   in this room, or "room": "mill:loft"
    #   {"exit": "mill:yard/north", "state": "closed"}
    #   {"weather": "storm"} {"season": "winter"} {"phase": "night"}
    #   {"place": "flooded", "min": 30}          a condition of the place
    #   {"chance": 25}                           percent
    #   {"target": {...}} {"subject": {...}} {"actor": {...}}   asked of another one in the same event
    #   {"event": {"direction": "north"}}        what the event says
    module Checks
      # key => [what goes with it, what it asks]: for the Studio, the documents and validation
      KEYS = {
        "always" => [:bool, "always, or never with false"], "rule" => [:text, "a named rule"],
        "compare" => [:compare, "two values: [left, operator, right]"], "has" => [:items, "carries an item (min: how many)"],
        "wearing" => [:items, "wears or wields an item"], "money" => [:numbers, "has at least this much money"],
        "in" => [:places, "is in a room, area, zone, territory or property"], "title" => [:texts, "has a title"],
        "companion" => [:any, "has a companion with them"], "vehicle" => [:any, "is aboard a vehicle like this"],
        "property" => [:any, "may do something on this property"], "territory" => [:texts, "whose territory this is"],
        "mechanism" => [:text, "a mechanism's state"], "exit" => [:text, "a way's state"], "weather" => [:texts, "the weather there"],
        "season" => [:texts, "the season there"], "phase" => [:texts, "the time of day there"], "place" => [:text, "a condition of the place"],
        "chance" => [:number, "percent of the time"], "target" => [:cond, "asked of the target"], "subject" => [:cond, "asked of what the trigger is at"],
        "actor" => [:cond, "asked of whoever did it"], "item" => [:cond, "asked of the item"], "event" => [:any, "what the event says"]
      }.freeze

      module_function

      # [met, why], or nil for a key that is not one of these.
      def one(engine, entity, key, val, cond, depth, room)
        return nil unless KEYS.key?(key)

        ok, why = ask(engine, entity, key, val, cond, depth, room)
        ok ? [true, nil] : [false, why]
      end

      def ask(engine, entity, key, val, cond, depth, room)
        case key
        when "always" then [val != false, "never"]
        when "rule" then rule(engine, entity, val, depth, room)
        when "compare" then compare(engine, entity, val, room)
        when "has"
          want = (cond["min"] || 1).to_i
          short = Array(val).reject { |ref| carried(engine, entity, ref) >= want }
          [short.empty?, short.map { |ref| "#{"#{want} x " if want > 1}#{proto_name(engine, ref)}" }.join(", ")]
        when "wearing"
          worn = entity && engine.gear.enabled? && YamiMUD::Gear.holder?(entity) ? engine.gear.worn_items(entity).keys.map(&:proto_id) : []
          [Array(val).any? { |ref| worn.include?(ref.to_s) }, "#{Array(val).map { |r| proto_name(engine, r) }.join(' or ')} worn or in hand"]
        when "money"
          short = val.is_a?(Hash) ? val.reject { |cur, n| entity.respond_to?(:balance) && entity.balance(cur.to_s) >= n.to_i } : {}
          [val.is_a?(Hash) && short.empty?, short.map { |cur, n| engine.economy.fmt(cur.to_s, n.to_i) }.join(", ")]
        when "in" then [Array(val).any? { |p| in?(engine, entity, p.to_s, room) }, "being at #{Array(val).map { |p| place_name(engine, p.to_s) }.join(' or ')}"]
        when "title"
          ach = engine.achievements
          [entity.is_a?(Character) && ach.active? && Array(val).any? { |t| quiet { ach.holds_title?(entity, t.to_s) } }, "the title #{Array(val).map { |t| ach.defs&.title(t.to_s)&.name || t }.join(' or ')}"]
        when "companion" then companion(engine, entity, val, room)
        when "vehicle" then vehicle(engine, entity, val)
        when "property"
          perm = val.is_a?(Hash) ? val["perm"].to_s : val.to_s
          where = val.is_a?(Hash) && val["room"] ? engine.world.room(val["room"]) : room
          [!where.nil? && entity.is_a?(Character) && (!engine.properties.active? || engine.properties.permit?(entity, perm, where)), "permission to #{perm.tr('_', ' ')} here"]
        when "territory" then territory(engine, entity, val, room)
        when "mechanism"
          where = cond["room"] ? engine.world.room(cond["room"]) : room
          m = where&.items&.find { |i| i.proto_id == val.to_s || i.id == val.to_s }
          [m && engine.interactions.state_of(m).to_s == cond["state"].to_s, "#{m ? ANSI.strip(m.name) : proto_name(engine, val)} being #{cond['state']}"]
        when "exit"
          rid, dir = val.to_s.split("/", 2)
          ex = engine.world.room(rid)&.get_exit(dir.to_s)
          [ex && exit_is?(ex, cond["state"] || "open"), "the way #{dir} being #{cond['state'] || 'open'}"]
        when "weather", "season", "phase"
          have = Values.time(engine, room, key)
          [Array(val).map(&:to_s).include?(have.to_s), "#{key == 'phase' ? 'the time of day' : "the #{key}"} being #{Array(val).join(' or ').tr('_', ' ')}"]
        when "place"
          n = room ? Values.read(engine, entity, "condition.#{val}", room).to_f : 0
          [n.positive? && n >= (cond["min"] || 0).to_f, "a place that is #{val.to_s.tr('_', ' ')}"]
        when "chance" then [rand * 100 < val.to_f, "luck"]
        when "target", "subject", "actor", "item"
          ctx = Context.current
          who = ctx&.role(key)
          return [false, "no #{key}"] unless who

          YamiMUD::Gear::Conditions.check(engine, who.is_a?(Room) ? nil : who, val, depth + 1, room: who.is_a?(Room) ? who : (ctx.place(who) || room))
        when "event" then event(val)
        end
      end

      def quiet
        yield
      rescue StandardError
        nil
      end

      def rule(engine, entity, id, depth, room)
        r = engine.logic.rule(id, near: Context.current&.near) or raise YamiMUD::Gear::Conditions::Broken, "the rule #{id} (there is none)"
        ok, why = YamiMUD::Gear::Conditions.check(engine, entity, r["when"], depth + 1, room: room)
        [ok, r["why"] || why]
      end

      def compare(engine, entity, val, room)
        left, op, right = val.is_a?(Hash) ? val.values_at("left", "op", "right") : val
        a = Values.read(engine, entity, left, room)
        b = right.is_a?(Array) ? right : Values.read(engine, entity, right, room)
        [Values.compare(a, op.to_s, b), "#{words(engine, left)} #{op_words(op, right)} #{Array(right).map { |x| words(engine, x) }.join(', ')}#{" (now #{YamiMUD::Gear::Conditions.fmt(a)})" if a.is_a?(Numeric) && Values.path?(left)}"]
      end

      def valid_compare!(v, at)
        left, op, right = v.is_a?(Hash) ? v.transform_keys(&:to_s).values_at("left", "op", "right") : v
        raise ValidationError, "#{at}: [left, operator, right], like [\"stat.agility\", \">=\", 20]" if (v.is_a?(Array) && v.size != 3) || !(v.is_a?(Array) || v.is_a?(Hash)) || op.nil? || right.nil?
        raise ValidationError, "#{at}: the operator is #{Values::OPS.keys.join(' ')}" unless Values::OPS.key?(op.to_s)
        raise ValidationError, "#{at}: #{op} compares with a list" if %w[in not_in].include?(op.to_s) && !right.is_a?(Array)

        raise ValidationError, "#{at}: one side has to be read from somebody or something (#{Values::PATHS.keys.join(', ')}), like stat.agility" unless [left, right].any? { |x| x.is_a?(String) && Values::PATH.match?(x) }

        [left, right].each do |x|
          m = x.is_a?(String) ? Values::PATH.match(x) : nil
          next unless m && !Values::PATHS.key?(m[1])

          raise ValidationError, "#{at}: '#{x}' cannot be read (#{Values::PATHS.keys.join(', ')})" if x.equal?(left)
        end
      end

      def op_words(op, _right) = { ">=" => "at least", ">" => "above", "<=" => "at most", "<" => "below", "=" => "", "!=" => "other than" }[op.to_s] || Values::OPS[op.to_s]

      def words(engine, x)
        m = x.is_a?(String) && Values.path?(x) ? Values::PATH.match(x) : nil
        return x.to_s unless m

        case m[1]
        when "stat", "natural" then engine.rpg.defs.find(m[2])&.name || m[2]
        when "resource", "resource_max" then (engine.rpg.defs.resource(m[2])&.name || m[2]) + (m[1] == "resource_max" ? " capacity" : "")
        when "skill" then engine.rpg.defs.find_skill(m[2])&.name || m[2]
        when "items" then proto_name(engine, m[2])
        else "#{m[1].tr('_', ' ')} #{m[2].tr('_', ' ')}"
        end
      end

      def carried(engine, entity, ref)
        return 0 unless entity.respond_to?(:items)

        stacks = engine.gear.enabled?
        entity.items.select { |i| i.proto_id == ref.to_s }.sum { |i| stacks ? YamiMUD::Gear::ItemData.qty(i) : 1 }
      end

      def proto_name(engine, ref) = ANSI.strip(engine.world.prototype(ref.to_s)&.name || ref.to_s)

      def in?(engine, entity, spec, room)
        kind, key = spec.split(":", 2)
        return false unless room

        case kind
        when "room" then room.id == key
        when "area" then room.area&.key == key
        when "zone" then engine.world.zone_chain(room.area).any? { |z| z.key == key }
        when "territory" then engine.territories.at(room).any? { |h| h.id == key }
        when "property" then engine.properties.at(room)&.id == key
        else room.id == spec
        end
      end

      def place_name(engine, spec)
        kind, key = spec.split(":", 2)
        w = engine.world
        name = case kind
               when "room" then w.room(key)&.name
               when "area" then w.areas[key]&.name
               when "zone" then w.geography.zones[key]&.name
               when "territory" then engine.territories.holding(key)&.name
               when "property" then engine.properties.estate(key)&.name
               else w.room(spec)&.name
               end
        ANSI.strip((name || spec).to_s)
      end

      def companion(engine, entity, val, room)
        cs = engine.companions
        words = "a companion"
        return [val == false, words] unless cs.enabled? && entity.is_a?(Character)

        spec = val.is_a?(Hash) ? val : {}
        words = "#{cs.defs.template(spec['template'])&.name || 'a companion'}#{" with a bond of #{spec['bond']}" if spec['bond']}#{' beside you' if spec['here']}"
        list = cs.companions_of(entity, spec["status"] || "active")
        list = list.select { |c| cs.template_of(c)&.id.to_s == spec["template"].to_s } if spec["template"]
        list = list.select { |c| cs.bond(c) >= spec["bond"].to_f } if spec["bond"]
        list = list.select { |c| c.room && c.room.equal?(room) } if spec["here"]
        [val == false ? list.empty? : !list.empty?, val == false ? "being without a companion" : words]
      end

      def vehicle(engine, entity, val)
        vs = engine.vehicles
        v = vs.enabled? && entity ? (entity.is_a?(Vehicle) ? entity : vs.vehicle_of(entity)) : nil
        return [val == false ? v.nil? : !v.nil?, val == false ? "being on foot" : "being aboard a vehicle"] unless val.is_a?(Hash)
        return [false, "being aboard a vehicle"] unless v
        return [false, "a vehicle of another kind"] if val["proto"] && !Array(val["proto"]).include?(v.proto_id)
        return [false, "a vehicle that is #{val['kind']}"] if val["kind"] && ![vs.noun(v).to_s, vs.category(v)&.id.to_s, vs.nature(v).to_s].include?(val["kind"].to_s)
        return [false, "a vehicle with power"] if val.key?("powered") && (vs.powered?(v) ? true : false) != val["powered"]

        have = Values.vehicle(engine, v, "condition")
        return [false, "a vehicle in better condition"] if val["condition"] && have.to_f < val["condition"].to_f

        [true, nil]
      end

      def territory(engine, entity, val, room)
        ts = engine.territories
        h = ts.active? ? ts.at(room).last : nil
        want = Array(val).map(&:to_s)
        ok = want.any? do |w|
          case w
          when "unclaimed" then h.nil? || !h.held?
          when "held" then h&.held?
          when "mine" then h&.held? && entity.is_a?(Character) && ts.acts_for?(entity, h.controller)
          when "allied" then h&.held? && entity.is_a?(Character) && (ts.acts_for?(entity, h.controller) || ts.standing_with(entity, h).to_s == "allied")
          else h&.id == w
          end
        end
        [ok, "territory that is #{want.join(' or ')}"]
      end

      def exit_is?(ex, state)
        case state.to_s
        when "open" then !ex.closed?
        when "closed" then ex.closed?
        when "locked" then ex.flag?("locked")
        when "unlocked" then !ex.flag?("locked")
        else false
        end
      end

      def event(val)
        data = Context.current&.data
        return [false, "an event"] unless data
        return [data.key?(val.to_s), val.to_s] unless val.is_a?(Hash)

        bad = val.reject { |k, want| want.is_a?(Array) ? want.any? { |w| Values.same?(data[k.to_s], w) } : Values.same?(data[k.to_s], want) }
        [bad.empty?, bad.map { |k, v| "#{k.to_s.tr('_', ' ')} being #{Array(v).join(' or ')}" }.join(", ")]
      end

      # Words for a condition nobody has asked yet (Gear::Conditions.describe).
      def describe(key, val, cond)
        case key
        when "always" then val == false ? "never" : "always"
        when "rule" then "the rule #{val.to_s.tr('_', ' ')}"
        when "compare"
          left, op, right = val.is_a?(Hash) ? val.values_at("left", "op", "right") : val
          "#{left.to_s.tr('._', '  ')} #{op_words(op, right)} #{Array(right).join(', ')}".squeeze(" ")
        when "has" then "carrying #{"#{cond['min']} x " if cond['min'].to_i > 1}#{Array(val).join(' and ')}"
        when "wearing" then "wearing #{Array(val).join(' or ')}"
        when "money" then Array(val.is_a?(Hash) ? val.map { |c, n| "#{n} #{c}" } : val).join(", ")
        when "in" then "in #{Array(val).join(' or ')}"
        when "chance" then "#{val}% of the time"
        when "target", "subject", "actor", "item" then "#{key}: #{YamiMUD::Gear::Conditions.describe(val)}"
        when "mechanism", "exit" then "#{val} #{cond['state'] || 'open'}"
        when "place" then "a place that is #{val}#{" (#{cond['min']})" if cond['min']}"
        else "#{key} #{val.is_a?(Hash) ? val.map { |a, b| "#{a} #{b}" }.join(', ') : Array(val).join(' or ')}"
        end
      end
    end
  end
end
