# frozen_string_literal: true

module YamiMUD
  module Logic
    # Values a condition may compare ({"compare": ["stat.strength", ">=", 20]}).
    # Only what is listed here can be read; nothing is evaluated, and there is
    # no way to anything private (accounts, connections, what people wrote).
    module Values
      # prefix => what it gives; a name follows unless the prefix says otherwise
      PATHS = {
        "stat" => "an effective statistic (stat.strength)", "natural" => "a statistic without modifiers (natural.strength)",
        "resource" => "how much of a resource there is now (resource.health)", "resource_max" => "its maximum",
        "skill" => "a proficiency's value (skill.swordsmanship)", "money" => "how much they have (money.crowns)",
        "standing" => "standing with a faction (standing.guild)", "quest" => "how often a quest was completed (quest.old_well)",
        "items" => "how many of an item they carry (items.town:lamp)", "prop" => "a property of theirs (prop.visits)",
        "companion" => "of their companion: companion.count, companion.bond, companion.level",
        "vehicle" => "of what they are aboard: vehicle.health, vehicle.condition, vehicle.crew",
        "env" => "a value of the place (env.temperature)", "condition" => "how strong a condition is there (condition.flooded)",
        "room" => "of the place: room.id, room.area, room.terrain, room.light, room.players, room.people",
        "time" => "of the calendar there: time.hour, time.day, time.month, time.year, time.season, time.phase, time.weather",
        "event" => "what the event says (event.direction)", "trigger" => "trigger.count: how often this has run",
        "random" => "a whole number from 1 (random.100)"
      }.freeze
      PATH = /\A([a-z_]+)\.([a-z0-9_:\-]+)\z/
      OPS = { "=" => "is", "==" => "is", "!=" => "is not", "<" => "is below", "<=" => "is at most", ">" => "is above", ">=" => "is at least",
              "in" => "is one of", "not_in" => "is none of", "has" => "has" }.freeze

      module_function

      def path?(x) = x.is_a?(String) && (m = PATH.match(x)) && PATHS.key?(m[1]) ? true : false

      # A literal is itself; a path is looked up. nil when there is none.
      def read(engine, entity, x, room)
        m = x.is_a?(String) ? PATH.match(x) : nil
        return x unless m && PATHS.key?(m[1])

        kind = m[1]
        name = m[2]
        case kind
        when "stat", "natural" then engine.rpg.enabled? && entity ? quiet { engine.rpg.value(entity, name, kind == "natural" ? :natural : :effective) } : nil
        when "resource" then entity && engine.rpg.resources? ? quiet { engine.rpg.resource_value(entity, name) } : nil
        when "resource_max" then entity && engine.rpg.resources? ? quiet { engine.rpg.resource_max(entity, name) } : nil
        when "skill" then entity && engine.rpg.enabled? && engine.rpg.skills? ? engine.rpg.skill_value(entity, name) : nil
        when "money" then entity.respond_to?(:balance) ? entity.balance(name) : nil
        when "standing" then entity.respond_to?(:standing) ? entity.standing(name) : nil
        when "quest" then entity.respond_to?(:quest_log) ? entity.quest_log["completed"][name].to_i : nil
        when "items" then Checks.carried(engine, entity, name)
        when "prop" then plain(entity && entity[name])
        when "companion" then companion(engine, entity, name)
        when "vehicle" then vehicle(engine, entity, name)
        when "env" then room ? plain(engine.world.env(room)[name]) : nil
        when "condition" then room ? engine.dynamics&.intensity("room:#{room.id}", name) || (engine.environment&.condition?(room, name) ? 1 : 0) : nil
        when "room" then place(engine, room, name)
        when "time" then time(engine, room, name)
        when "event" then plain(Context.current&.data&.[](name))
        when "trigger" then Context.current&.data&.[]("trigger_#{name}")
        when "random" then rand(1..[name.to_i, 1].max)
        end
      end

      def quiet
        yield
      rescue StandardError
        nil
      end

      def plain(v) = v.is_a?(Numeric) || v.is_a?(String) || v == true || v == false ? v : (v.is_a?(Array) ? v.grep_v(Hash) : nil)

      def companion(engine, entity, name)
        cs = engine.companions
        return nil unless cs.enabled? && entity.is_a?(Character)

        list = cs.companions_of(entity, "active")
        case name
        when "count" then list.size
        when "bond" then list.map { |c| cs.bond(c) }.max || 0
        when "level" then list.map { |c| cs.level(c) }.max || 0
        end
      end

      def vehicle(engine, entity, name)
        vs = engine.vehicles
        v = vs.enabled? && entity ? (entity.is_a?(Vehicle) ? entity : vs.vehicle_of(entity)) : nil
        return nil unless v

        case name
        when "health" then quiet { engine.combat.vital_value(v) }
        when "condition"
          max = quiet { engine.rpg.resource_max(v, engine.combat.vital_id(v)) }.to_f
          max.positive? ? (100.0 * quiet { engine.combat.vital_value(v) }.to_f / max).round : nil
        when "crew" then vs.occupants(v).size
        when "powered" then vs.powered?(v) ? true : false
        end
      end

      def place(engine, room, name)
        return nil unless room

        case name
        when "id" then room.id
        when "area" then room.area&.key
        when "terrain" then engine.world.terrain_of(room)&.id&.to_s
        when "light" then engine.environment&.light(room)
        when "players" then room.characters.size
        when "people" then room.actors.size
        end
      end

      def time(engine, room, name)
        env = engine.environment or return nil
        return env.weather(room) if name == "weather" && room

        c = room ? env.clock_for(room) : env.clock
        %w[hour day month year season phase].include?(name) && c.respond_to?(name) ? c.public_send(name) : nil
      end

      def compare(left, op, right)
        case op
        when "=", "==" then same?(left, right)
        when "!=" then !same?(left, right)
        when "in" then Array(right).any? { |x| same?(left, x) }
        when "not_in" then Array(right).none? { |x| same?(left, x) }
        when "has" then left.is_a?(Array) ? left.any? { |x| same?(x, right) } : left.to_s.include?(right.to_s)
        else
          a = number(left)
          b = number(right)
          return false if a.nil? || b.nil?

          case op
          when "<" then a < b
          when "<=" then a <= b
          when ">" then a > b
          when ">=" then a >= b
          else false
          end
        end
      end

      def same?(a, b)
        x = number(a)
        y = number(b)
        return x == y if x && y

        a == b || a.to_s == b.to_s
      end

      def number(v)
        case v
        when Numeric then v.to_f
        when String then Float(v, exception: false)
        end
      end
    end
  end
end
