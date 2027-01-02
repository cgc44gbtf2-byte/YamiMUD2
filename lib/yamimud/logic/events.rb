# frozen_string_literal: true

module YamiMUD
  module Logic
    # What a trigger can be on: a name for builders, and the engine's event
    # behind it. `before` ones come before something happens and may refuse it.
    #
    # roles: role => the event's key for it (or a way to find it): what a
    # trigger can be attached to, besides where it happens.
    # data: values of the event that conditions and texts may use.
    # seen: things and NPCs in the same room can have a trigger on it too; they
    # are its subject then (a guard who speaks when somebody comes in).
    class EventDef
      attr_reader :name, :bus, :before, :roles, :data, :doc, :cat, :seen

      def initialize(name, bus, doc, cat: "other", before: false, roles: {}, data: {}, only: nil, seen: false)
        @name = name
        @seen = seen
        @bus = bus
        @doc = doc
        @cat = cat
        @before = before
        @roles = roles
        @data = data
        @only = only
      end

      # Is this what it is called after? (one event of the engine can stand for two)
      def fits?(event) = @only.nil? || @only.call(event)

      def role(event, name)
        r = @roles[name] or return nil
        r.respond_to?(:call) ? r.call(event) : event[r]
      end

      def values(event)
        @data.to_h do |k, r|
          v = begin
            r.respond_to?(:call) ? r.call(event) : event[r]
          rescue StandardError
            nil
          end
          [k.to_s, Events.plain(v)]
        end.compact
      end
    end

    module Events
      module_function

      # Only plain values reach conditions and texts: names and ids of things.
      def plain(v)
        case v
        when Numeric, true, false, nil then v
        when String then v.size > 200 ? v[0, 200] : v
        when Symbol then v.to_s
        when Entity then v.id
        else v.respond_to?(:id) && v.id.is_a?(String) ? v.id : nil
        end
      end

      a = :actor
      R = ->(key) { ->(e) { (x = e[key]).is_a?(String) ? nil : x } }
      LIST = [
        # -- moving
        ["before_move", :before_move, "somebody is about to go through a way", { cat: "movement", before: true, roles: { actor: a, subject: a, room: :from, exit: :exit, target: :to }, data: { direction: ->(e) { e[:exit]&.direction }, from: :from, to: :to } }],
        ["enter", :actor_entered, "somebody has come into a room", { cat: "movement", seen: true, roles: { actor: a, subject: a, room: :room }, data: { direction: :direction, from: :from, to: :room } }],
        ["leave", :actor_left, "somebody has left a room", { cat: "movement", seen: true, roles: { actor: a, subject: a, room: :room }, data: { direction: :direction, from: :room } }],
        ["login", :character_login, "a player has entered the game", { cat: "movement", roles: { actor: :character, subject: :character } }],
        ["logout", :character_logout, "a player leaves the game", { cat: "movement", roles: { actor: :character, subject: :character } }],
        # -- looking, touching, talking
        ["examine", :examined, "somebody looks at something or somebody", { cat: "interaction", roles: { actor: a, subject: :target, target: :target, room: :room } }],
        ["search", :search, "somebody searches a room", { cat: "interaction", roles: { actor: a, subject: a, room: :room } }],
        ["say", :said, "somebody says something in a room", { cat: "interaction", seen: true, roles: { actor: a, subject: a, room: :room }, data: { text: ->(e) { e[:message].to_s.downcase.gsub(/[^a-z0-9 ]/, "").strip } } }],
        ["talk", :talked, "somebody talks to an NPC", { cat: "interaction", roles: { actor: a, subject: :npc, target: :npc, room: :room } }],
        ["before_door", :before_door, "somebody is about to open, close, lock or unlock a door", { cat: "interaction", before: true, roles: { actor: a, subject: a, room: :room, exit: :exit }, data: { action: :action, direction: ->(e) { e[:exit]&.direction } } }],
        ["door", :door_changed, "a door was opened, closed, locked or unlocked", { cat: "interaction", seen: true, roles: { actor: a, room: :room, exit: :exit }, data: { direction: ->(e) { e[:exit]&.direction }, closed: ->(e) { e[:exit]&.closed? }, locked: ->(e) { e[:exit]&.flag?("locked") } } }],
        ["before_operate", :before_operate, "somebody is about to use a mechanism", { cat: "interaction", before: true, roles: { actor: a, subject: :item, item: :item }, data: { verb: :verb, state: :state } }],
        ["operate", :operated, "somebody has used a mechanism", { cat: "interaction", roles: { actor: a, subject: :item, item: :item }, data: { verb: :verb } }],
        ["mechanism", :mechanism_changed, "a mechanism has changed its state", { cat: "interaction", seen: true, roles: { actor: a, subject: :item, item: :item }, data: { from: :from, to: :to } }],
        ["sit", :furniture_used, "somebody uses furniture", { cat: "interaction", roles: { actor: a, subject: :item, item: :item }, data: { position: :position } }],
        # -- things
        ["before_get", :before_transfer, "somebody is about to pick something up or to be handed it", { cat: "items", before: true, roles: { actor: ->(e) { e[:to].is_a?(Actor) ? e[:to] : e[:actor] }, subject: :entity, item: :entity }, data: { reason: :reason }, only: ->(e) { e[:entity].is_a?(Item) && e[:to].is_a?(Actor) } }],
        ["before_drop", :before_transfer, "somebody is about to put something down or to give it away", { cat: "items", before: true, roles: { actor: ->(e) { e[:from].is_a?(Actor) ? e[:from] : e[:actor] }, subject: :entity, item: :entity, target: ->(e) { e[:to].is_a?(Actor) ? e[:to] : nil } }, data: { reason: :reason }, only: ->(e) { e[:entity].is_a?(Item) && e[:from].is_a?(Actor) } }],
        ["get", :transferred, "somebody has picked something up or been handed it", { cat: "items", roles: { actor: ->(e) { e[:to].is_a?(Actor) ? e[:to] : e[:actor] }, subject: :entity, item: :entity }, data: { reason: :reason }, only: ->(e) { e[:entity].is_a?(Item) && e[:to].is_a?(Actor) } }],
        ["drop", :transferred, "somebody has put something down or given it away", { cat: "items", roles: { actor: ->(e) { e[:from].is_a?(Actor) ? e[:from] : e[:actor] }, subject: :entity, item: :entity, target: ->(e) { e[:to].is_a?(Actor) ? e[:to] : nil } }, data: { reason: :reason }, only: ->(e) { e[:entity].is_a?(Item) && e[:from].is_a?(Actor) } }],
        ["before_equip", :before_equip, "somebody is about to wear or wield something", { cat: "items", before: true, roles: { actor: a, subject: :item, item: :item } }],
        ["equip", :item_equipped, "somebody wears or wields something", { cat: "items", roles: { actor: a, subject: :item, item: :item } }],
        ["before_unequip", :before_unequip, "somebody is about to take something off", { cat: "items", before: true, roles: { actor: a, subject: :item, item: :item } }],
        ["unequip", :item_unequipped, "somebody has taken something off", { cat: "items", roles: { actor: a, subject: :item, item: :item }, data: { reason: :reason } }],
        ["item_broken", :item_broken, "a thing breaks", { cat: "items", roles: { actor: a, subject: :item, item: :item } }],
        # -- fights
        ["fight", :combat_hostility, "somebody attacks somebody", { cat: "combat", seen: true, roles: { actor: :attacker, subject: :target, target: :target } }],
        ["fight_over", :combat_participant_left, "somebody is out of a fight", { cat: "combat", roles: { actor: a, subject: a }, data: { reason: :reason } }],
        ["damage", :combat_damage_applied, "somebody is hurt by an attack", { cat: "combat", roles: { actor: ->(e) { e[:outcome]&.attacker }, subject: :target, target: :target }, data: { amount: :amount, critical: ->(e) { e[:outcome].respond_to?(:crit) ? e[:outcome].crit : nil } } }],
        ["defend", :combat_defense_succeeded, "somebody has dodged, parried or blocked", { cat: "combat", roles: { actor: ->(e) { e[:outcome]&.defender }, subject: ->(e) { e[:outcome]&.defender }, target: ->(e) { e[:outcome]&.attacker } }, data: { result: :result } }],
        ["heal", :resource_changed, "somebody gets health back", { cat: "combat", roles: { actor: :entity, subject: :entity }, data: { amount: ->(e) { e[:value].to_f - e[:was].to_f }, value: :value, resource: :resource }, only: ->(e) { e[:value].to_f > e[:was].to_f } }],
        ["defeat", :combat_character_defeated, "somebody is defeated", { cat: "combat", seen: true, roles: { actor: ->(e) { e[:controller] || e[:by] }, subject: :entity, target: :entity }, data: { outcome: :outcome } }],
        ["death", :combat_character_died, "somebody dies", { cat: "combat", seen: true, roles: { actor: :by, subject: :entity, target: :entity } }],
        ["recover", :combat_character_recovered, "somebody is on their feet again after a defeat", { cat: "combat", roles: { actor: :entity, subject: :entity } }],
        ["ability", :technique_used, "somebody has used a technique", { cat: "combat", roles: { actor: :entity, subject: :entity }, data: { technique: :technique, action: :action } }],
        ["state", :combat_state_changed, "a combat state begins or ends", { cat: "combat", roles: { actor: :entity, subject: :entity }, data: { state: :state, added: :added } }],
        ["transform", :transformation_applied, "somebody is transformed", { cat: "combat", roles: { actor: :entity, subject: :entity }, data: { transformation: ->(e) { e[:transformation] || e[:id] } } }],
        ["spawn", :entity_spawned, "an NPC, item or vehicle appears", { cat: "world", roles: { subject: :entity, item: ->(e) { e[:entity].is_a?(Item) ? e[:entity] : nil } } }],
        # -- work
        ["before_extract", :before_extract, "somebody is about to take from a deposit", { cat: "work", before: true, roles: { actor: :character, subject: :character }, data: { deposit: :deposit, activity: :activity } }],
        ["extract", :resource_extracted, "somebody has taken from a deposit", { cat: "work", roles: { actor: :character, subject: :character }, data: { deposit: :deposit, resource: :resource, amount: :amount } }],
        ["harvest", :harvested, "somebody has gathered from a plant or the like", { cat: "work", roles: { actor: a, subject: :node, item: :node } }],
        ["before_craft", :before_craft, "somebody is about to make something", { cat: "work", before: true, roles: { actor: a, subject: a }, data: { recipe: :recipe } }],
        ["craft", :item_crafted, "somebody has made something", { cat: "work", roles: { actor: a, subject: a }, data: { recipe: :recipe, outcome: :outcome } }],
        # -- money
        ["before_buy", :before_buy, "somebody is about to buy in a shop", { cat: "trade", before: true, roles: { actor: a, subject: :keeper, target: :keeper }, data: { shop: :shop_id } }],
        ["buy", :bought, "somebody has bought in a shop", { cat: "trade", roles: { actor: a, subject: :keeper, target: :keeper }, data: { shop: :shop_id } }],
        ["sell", :sold, "somebody has sold to a shop", { cat: "trade", roles: { actor: a, subject: :keeper, target: :keeper }, data: { shop: :shop_id } }],
        ["trade", :economy_trade, "two players have traded", { cat: "trade", roles: { actor: :a, target: :b, subject: :a } }],
        # -- getting on
        ["quest_accepted", :quest_accepted, "somebody takes up a quest", { cat: "progress", roles: { actor: a, subject: a }, data: { quest: :quest } }],
        ["quest_progress", :quest_progress, "a part of a quest is done", { cat: "progress", roles: { actor: a, subject: a }, data: { quest: :quest, objective: :objective } }],
        ["before_quest_complete", :before_quest_complete, "somebody is about to complete a quest", { cat: "progress", before: true, roles: { actor: a, subject: a, target: :giver }, data: { quest: :quest } }],
        ["quest_completed", :quest_completed, "somebody has completed a quest", { cat: "progress", roles: { actor: a, subject: a }, data: { quest: :quest } }],
        ["achievement", :achievement_earned, "somebody has earned an achievement", { cat: "progress", roles: { actor: :character, subject: :character }, data: { achievement: :achievement } }],
        ["skill_rank", :skill_rank_advanced, "somebody has a new rank in a proficiency", { cat: "progress", roles: { actor: :entity, subject: :entity }, data: { skill: :skill, rank: :rank } }],
        ["reputation", :reputation_changed, "somebody's standing with a faction changes", { cat: "progress", roles: { actor: a, subject: a }, data: { faction: :faction, from: :from, to: :to } }],
        # -- companions, vehicles, holdings
        ["summon", :entity_summoned, "a companion appears", { cat: "companions", roles: { actor: :by, subject: :entity, target: :entity } }],
        ["dismiss", :entity_dismissed, "a companion is sent away", { cat: "companions", roles: { actor: :by, subject: :entity, target: :entity } }],
        ["before_board", :vehicle_boarding, "somebody is about to get on or into a vehicle", { cat: "vehicles", before: true, roles: { actor: a, subject: :vehicle, target: :vehicle }, data: { position: :position } }],
        ["board", :boarded, "somebody is aboard", { cat: "vehicles", roles: { actor: a, subject: :vehicle, target: :vehicle }, data: { position: :position } }],
        ["disembark", :left, "somebody has left a vehicle", { cat: "vehicles", roles: { actor: a, subject: :vehicle, target: :vehicle }, data: { reason: :reason }, only: ->(e) { e[:vehicle].is_a?(Vehicle) } }],
        ["before_drive", :vehicle_departing, "a vehicle is about to set off", { cat: "vehicles", before: true, roles: { actor: :by, subject: :vehicle, room: ->(e) { e[:plan]&.from }, exit: ->(e) { e[:plan]&.exit } }, data: { direction: ->(e) { e[:plan]&.exit&.direction } } }],
        ["drive", :moved, "a vehicle has arrived in a room", { cat: "vehicles", roles: { actor: :by, subject: :vehicle, room: :to }, data: { direction: :direction }, only: ->(e) { e[:vehicle].is_a?(Vehicle) } }],
        ["power", :powered, "a vehicle is switched on or off", { cat: "vehicles", roles: { actor: :by, subject: :vehicle }, data: { on: :on } }],
        ["before_claim", :before_territory_claim, "somebody is about to claim a territory", { cat: "holdings", before: true, roles: { actor: :character, subject: :character }, data: { territory: :territory } }],
        ["territory", :territory_state_changed, "a territory is claimed, contested, given up...", { cat: "holdings", data: { territory: :territory, from: :from, to: :to } }],
        ["structure", :construction_completed, "a structure is finished", { cat: "holdings", data: { structure: :structure, blueprint: :blueprint } }],
        # -- the world
        ["weather", :weather_changed, "the weather changes", { cat: "world", data: { from: :from, to: :to, scope: :scope } }],
        ["condition", :condition_changed, "a place gets or loses a condition", { cat: "world", seen: true, roles: { room: ->(e) { e[:scope].to_s.start_with?("room:") ? e[:scope].to_s.delete_prefix("room:") : nil } }, data: { name: :name, value: :value, scope: :scope } }],
        ["exposure", :exposure_started, "somebody begins to suffer from a place", { cat: "world", roles: { actor: :entity, subject: :entity }, data: { exposure: :exposure } }],
        ["hour", :game_hour, "an hour of the game's time has begun", { cat: "world", data: { hour: ->(e) { e[:clock]&.hour }, calendar: :calendar } }],
        ["day_phase", :time_phase, "dawn, day, dusk, night...", { cat: "world", data: { phase: :phase, calendar: :calendar } }],
        ["season", :season_changed, "a season begins", { cat: "world", data: { season: :season, calendar: :calendar } }],
        # -- this system's own
        ["timer", :logic_timer, "a timer of this system runs out (attach the trigger to its owner)", { cat: "logic", roles: { actor: a, subject: :owner, room: :room }, data: { timer: :timer, runs: :runs } }],
        ["custom", :custom_event, "an event of the game's own (\"custom:name\")", { cat: "logic", seen: true, roles: { actor: a, subject: :subject, target: :target, room: :room }, data: {} }]
      ].freeze
      DEFS = LIST.to_h { |name, bus, doc, o| [name, EventDef.new(name, bus, doc, **o)] }.freeze
      ON = /\A([a-z_]+)(?::([a-z][a-z0-9_]{0,47}))?\z/

      # [definition, name] of "enter", "custom:bell"; nil when there is none.
      def find(text)
        m = ON.match(text.to_s) or return nil
        d = DEFS[m[1]] or return nil
        return nil if (m[1] == "custom") != !m[2].nil?

        [d, m[2]]
      end

      def names = DEFS.keys
    end

    # Where a trigger is: "room:mill:yard", "npc:mill:miller", ... A trigger
    # may be at several places, or at none: then things name it themselves
    # ("triggers" in their properties, or the trigger command).
    module Places
      KINDS = {
        "world" => "everywhere", "room" => "a room", "exit" => "a way out of a room (exit:town:square/north)", "area" => "an area", "zone" => "a zone with everything in it",
        "player" => "every player's character (player:*)", "npc" => "NPCs of a prototype, or all (npc:*)", "item" => "items of a prototype, or all (item:*)",
        "companion" => "companions of a template, or all", "vehicle" => "vehicles, mounts and machines of a prototype, or all",
        "mechanism" => "mechanisms of a prototype, or all", "structure" => "structures of a blueprint", "property" => "a property", "territory" => "a territory",
        "deposit" => "a deposit"
      }.freeze
      FORM = {
        "world" => /\Aworld\z/, "room" => /\Aroom:[a-z0-9_]+:[a-z0-9_]+\z/, "exit" => %r{\Aexit:[a-z0-9_]+:[a-z0-9_]+/[a-z]+\z}, "area" => /\Aarea:[a-z0-9_]+\z/,
        "zone" => /\Azone:[a-z0-9_]+\z/, "player" => /\Aplayer:\*\z/, "deposit" => /\Adeposit:[a-z0-9_:\-]+\z/
      }.freeze
      PROTO = /\A[a-z]+:(?:\*|[a-z0-9_]+(?::[a-z0-9_]+)?)\z/

      module_function

      def check!(place, area = nil)
        p = place.to_s
        kind = p.split(":", 2).first
        raise ValidationError, "attach: '#{p}' (known: #{KINDS.keys.join(', ')})" unless KINDS.key?(kind) && (FORM[kind] || PROTO).match?(p)
        return p unless area
        # (an area's record is at things of that area, a zone's at things of that zone)
        area = Reach.of(area)
        ok = case kind
             when "room", "exit", "npc", "item", "vehicle", "mechanism" then area.area?(p.split(":")[1])
             when "area" then area.area?(p.split(":")[1])
             when "zone" then area.zone?(p.split(":")[1])
             else false
             end
        raise ValidationError, "attach: #{area.what == 'area' ? 'an' : 'a'} #{area.what}'s trigger is at something of that #{area.what} (#{area}), not at #{p}" unless ok

        p
      end

      # The places a room is in, the nearest first.
      def of_room(engine, room, kinds)
        return [] unless room

        out = []
        out << "room:#{room.id}" if kinds.include?("room")
        if kinds.include?("property") && engine.properties.active? && (p = engine.properties.at(room))
          out << "property:#{p.id}"
        end
        if kinds.include?("structure") && engine.construction.active? && (s = engine.construction.structure_at(room))
          out << "structure:#{s['blueprint']}"
        end
        engine.territories.at(room).reverse_each { |h| out << "territory:#{h.id}" } if kinds.include?("territory") && engine.territories.active?
        out << "area:#{room.area.key}" if room.area && kinds.include?("area")
        engine.world.zone_chain(room.area).each { |z| out << "zone:#{z.key}" } if room.area && kinds.include?("zone")
        out
      end

      def of_thing(engine, e, kinds)
        out = []
        case e
        when Character then out << "player:*" if kinds.include?("player")
        when Vehicle
          out << "vehicle:#{e.proto_id}" << "vehicle:*" if kinds.include?("vehicle")
        when Mobile
          cs = engine.companions
          if kinds.include?("companion") && cs.active? && cs.companion?(e)
            out << "companion:#{cs.template_of(e)&.id}" << "companion:*"
          end
          out << "npc:#{e.proto_id}" << "npc:*" if kinds.include?("npc")
        when Item
          out << "item:#{e.proto_id}" << "item:*" if kinds.include?("item")
          out << "mechanism:#{e.proto_id}" << "mechanism:*" if kinds.include?("mechanism") && engine.interactions&.mech_spec(e)
        end
        out
      end
    end
  end
end
