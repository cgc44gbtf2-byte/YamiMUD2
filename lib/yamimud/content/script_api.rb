# frozen_string_literal: true

module YamiMUD
  module Content
    # The stable, documented facade passed to content hooks, behaviours and
    # timers. Content code is trusted and may reach `engine` directly, but
    # using this API keeps packs insulated from engine internals.
    #
    # Everything here is public API: 1.x adds to it and never removes or
    # renames (docs/STABILITY.md). What #engine and the systems (#rpg,
    # #combat, ...) offer beyond their documents is internal.
    #
    #   every 600 do |api|
    #     api.world.players.each { |c| api.tell(c, "The bell tolls.") }
    #   end
    #
    # Rules that hold for every method unless its own comment differs:
    #
    # Errors:: ValidationError, with a message fit to show the player, when
    #          the game refuses. An error a hook lets through is logged
    #          against its pack and the server carries on.
    # Permissions:: none are checked: the calling pack decides who may.
    # Thread-safety:: the game loop only (hooks, commands and timers run
    #                 there). Never call it from a thread of your own.
    # Persistence:: what changes the world or a character is saved with the
    #               next autosave; there is nothing to call.
    class ScriptAPI
      # The running Engine. Reaching through it is allowed and not promised to
      # stay the same: prefer the methods here.
      attr_reader :engine

      def initialize(engine)
        @engine = engine
      end

      # The World: rooms, areas, entities, prototypes.
      def world = @engine.world

      # The EventBus. In a pack, +on+ is the usual way to subscribe: it is undone
      # when the pack reloads.
      def events = @engine.events

      # The Content::Registry of everything packs defined.
      def content = @engine.content

      # A server setting by its dotted name, e.g. api.config("server.name");
      # nil when there is none. Read-only.
      def config(key) = @engine.config[key]

      # Writes a line to the server log, marked as content's. Never log secrets.
      def log(message) = Log.info("[content] #{message}")

      # -- output ------------------------------------------------------------

      # Sends text to one character (colour tags allowed). Does nothing for nil
      # or for someone without a connection.
      # kind::     what kind of message it is ("quests", "combat", a pack's own
      #            message_category): players can hide kinds, clients sort by
      #            them. Without it: the kind of whatever this happens in.
      # priority:: "low", "normal", "high" (shown even if the kind is hidden)
      #            or "urgent".
      def tell(character, message, kind: nil, priority: nil) = of_kind(kind, priority) { character&.send_text(message) }

      # Sends text to everyone in a room.
      #
      # except:: one character, or several, who don't get it.
      def broadcast(room, message, except: nil, kind: nil, priority: nil) = of_kind(kind, priority) { room&.broadcast(message, except: except) }

      # Tells every player in the game, marked as an announcement.
      def announce(message) = @engine.announce(message)

      # A text in the game's language, by its key; the English given
      # here when there is no translation (docs/LOCALIZATION.md).
      #
      #   api.t("my_pack.shop.sold", "You sell %{item}.", item: item.name)
      #
      # Returns a String. Never raises for a translation that is missing or wrong.
      def t(key, english = nil, **vars) = @engine.localization.t(key, english, **vars)

      # -- NPC actions -------------------------------------------------------

      # An actor says something aloud: the room sees it and :said is published.
      # Does nothing for an actor who is nowhere.
      def say(actor, message)
        room = actor.room or return
        room.broadcast("{yellow}#{actor.pn} says, '#{message}'{x}", except: actor)
        @engine.events.publish(:said, actor: actor, room: room, message: message)
      end

      # An actor does something ("nods."): the room sees their name and the
      # message, and :emoted is published.
      def emote(actor, message)
        room = actor.room or return
        room.broadcast("#{actor.pn} #{message}", except: actor)
        @engine.events.publish(:emoted, actor: actor, room: room, message: message)
      end

      # Moves an actor through an exit, honouring closed doors and
      # :before_move vetoes. Returns true on success.
      def move(actor, direction)
        room = actor.room or return false
        ex = room.get_exit(Directions.normalize(direction))
        return false if ex.nil? || ex.closed?

        dest = world.room(ex.to) or return false
        ev = @engine.events.publish(:before_move, actor: actor, from: room, to: dest, exit: ex)
        return false if ev.cancelled?

        world.move_actor(actor, dest, direction: ex.direction)
        true
      end

      # Moves through a random open exit, staying inside the NPC's area
      # unless `roam: true`.
      def wander(npc, roam: false)
        room = npc.room or return false
        options = room.exits.values.reject(&:closed?).select do |ex|
          dest = world.room(ex.to)
          dest && (roam || dest.area.equal?(room.area))
        end
        return false if options.empty?

        move(npc, options.sample.direction)
      end

      # -- world -------------------------------------------------------------

      # Makes an entity from a prototype and puts it in a room, a container or an
      # actor. Returns the entity.
      #
      #   api.spawn("mygame:glow_lantern", into: character)
      #
      # Raises ValidationError when there is no such prototype. Saved with the
      # world.
      def spawn(proto_ref, into:) = world.spawn(proto_ref, into: into)

      # Removes an entity from the world for good.
      #
      # Raises ValidationError for a player's character.
      def destroy(entity) = world.destroy(entity)

      # A character in the game now, by name in any case; nil when they are not.
      def find_player(name) = world.character(name)

      # A Room by its reference ("area:room"); nil when there is none.
      def room(ref) = world.room(ref)

      # The player characters in a room ([] for nil), as an Array.
      def players_in(room) = room ? room.characters : []

      # -- client protocols --------------------------------------------------

      # The statistics library (RPG::Library): api.rpg.value(npc, :strength),
      # api.rpg.apply_modifier(char, stat: :speed, op: "percent", value: 10, source: "spell:haste", duration: 60)
      def rpg = @engine.rpg

      # Sends a GMCP message to a character's client, e.g.
      #   api.gmcp(char, "Char.Vitals", { "hp" => 10, "maxhp" => 20 })
      # Nothing is sent to a client that didn't ask for the package. Declare a
      # package of your own with the DSL's +gmcp_package+ (docs/PROTOCOLS.md).
      def gmcp(character, package, data = nil) = character&.session&.gmcp(package, data)

      # Pushes changed MSDP values to the character's client now.
      def msdp_update(character) = character&.session&.protocols&.msdp_update!

      # Mudlet sound/music via GMCP Client.Media (MSP over GMCP). Options per
      # Mudlet: name (required), url, type ("sound"|"music"), tag, volume,
      # fadein, fadeout, start, finish, loops, priority, continue, key.
      def media_play(character, name:, **opts) = gmcp(character, "Client.Media.Play", { "name" => name }.merge(stringify(opts)))

      # Stops media started with #media_play (all of it, or what matches a tag or name).
      def media_stop(character, **opts) = gmcp(character, "Client.Media.Stop", stringify(opts))

      # Has the client fetch a sound or piece of music before it is needed.
      def media_load(character, name:, url: nil) = gmcp(character, "Client.Media.Load", { "name" => name, "url" => url }.compact)

      # Updates Discord rich presence for Mudlet users (External.Discord.Status).
      def discord_status(character, **fields) = gmcp(character, "External.Discord.Status", stringify(fields))

      # What is known of a character's client: a Hash with :client, :transport,
      # :terminal, :size, :charset, :color, :tls and the protocols in use. nil
      # without a connection. For staff and diagnosis: don't show it to others.
      def client_info(character) = character&.session&.protocols&.info

      # -- records, money, reputation, quests (engine.gameplay) ----------------

      # Copies of builder records of a type (shops, quests, factions, events,
      # templates, or a pack's own record types): [{key, id, where, data}].
      def records(type)
        index = @engine.gameplay&.index || Gameplay::RecordIndex.new(world)
        index.all(type).map { |e| { "key" => e.key, "id" => e.id, "where" => e.where, "data" => Props.deep_copy(e.data) } }
      end

      # One builder record of a type, by its key: {key, id, where, data}, or nil.
      # The data is a copy; changing it changes nothing.
      def record(type, key)
        index = @engine.gameplay&.index || Gameplay::RecordIndex.new(world)
        e = index.get(type, key) or return nil
        { "key" => e.key, "id" => e.id, "where" => e.where, "data" => Props.deep_copy(e.data) }
      end

      # The name of the game's default currency.
      def currency = @engine.gameplay&.default_currency || (@engine.config["world.currency"] || "coins").to_s

      # How much money a character has, in a currency (the default one).
      def balance(character, cur = currency) = character.balance(cur)

      # Gives (negative: takes) money; returns false if they cannot pay.
      def pay(character, amount, cur = currency)
        n = amount.to_i
        eco = @engine.economy
        if n.positive?
          eco.issue(to: character, cur: cur, amount: n, source: "script", force: true)
        elsif n.negative?
          eco.destroy(from: character, cur: cur, amount: -n, sink: "script")
        end
        true
      rescue ValidationError
        false
      end

      # A character's standing with a faction: an Integer, 0 when they never met.
      def standing(character, faction) = character.standing(faction)

      # Changes standing (allies and rivals follow when gameplay is on).
      def adjust_standing(character, faction, amount, reason: :content)
        return character.adjust_reputation(faction, amount) unless @engine.gameplay

        @engine.gameplay.factions.adjust(character, faction, amount, reason: reason)[faction.to_s] || character.standing(faction)
      end

      # Whether a character is on a quest now.
      def quest_active?(character, key) = character.quest_log["active"].key?(key.to_s)

      # How often a character has finished a quest.
      def quest_completions(character, key) = character.quest_log["completed"][key.to_s].to_i

      # -- autonomous NPCs (engine.brain) -------------------------------------

      # An autonomous NPC's AI::Mind (needs, memories, relationships); nil for
      # one without a mind.
      def mind(npc) = @engine.brain&.mind(npc)

      # Has an NPC decide again soon, after +delay+ seconds (never later than it
      # would have).
      def think(npc, delay = 0) = @engine.brain&.poke(npc, delay)

      # How NPCs' memories name someone: characters by name, others by id.
      def relation_id(actor) = actor.is_a?(Character) ? "c:#{actor.name.downcase}" : "n:#{actor.id}"

      # Gives an NPC a memory.
      #
      # kind::     what sort, e.g. "seen" or "helped".
      # subject::  whom or what (see #relation_id).
      # salience:: how much it matters; higher is kept longer.
      #
      # Does nothing for an NPC without a mind.
      def remember(npc, kind, subject, salience: 3)
        mind(npc)&.remember(kind.to_s, subject.to_s, now: Time.now.to_f, room: npc.room&.id, salience: salience)
      end

      # How much an NPC likes someone: an Integer, 0 for a stranger, negative for
      # dislike.
      def affinity(npc, actor) = mind(npc)&.affinity(relation_id(actor)).to_i

      # Changes how much an NPC likes someone, within the engine's limits.
      # Returns the new value (nil for an NPC without a mind).
      def adjust_affinity(npc, actor, amount)
        mind(npc)&.relate!(relation_id(actor), affinity: amount, familiarity: 1, now: Time.now.to_f)&.dig("a")
      end

      # Marks a room dangerous for some seconds: NPCs there and next door
      # notice, and decide whether to flee or investigate.
      def danger(room, level: 1.0, seconds: 60) = @engine.brain&.danger!(room, level: level, seconds: seconds)

      # Has the minds in a room notice something; a striking event (a high
      # salience) makes them reconsider soon.
      def notice(room, subject, salience: 5) = @engine.brain&.notice(room, subject.to_s, salience: salience)

      # -- interactive world ----------------------------------------------------

      # The state of a mechanism (a lever, a door's lock, a machine).
      def mechanism_state(item) = @engine.interactions.state_of(item)

      # Puts a mechanism in one of its states and runs what follows, linked
      # mechanisms included. Does nothing for a state it doesn't have.
      def set_mechanism(item, state, actor: nil) = @engine.interactions.set_state(item, state.to_s, actor: actor)

      # Damages a thing that has durability; at none left it breaks. Returns its
      # state. (Creatures are hurt through #combat.)
      #
      # Raises ValidationError for a thing that can't be damaged.
      def damage(item, amount, actor: nil) = @engine.interactions.damage(item, amount, actor: actor)
      def gear = @engine.gear # equipment, crafting, sets, loot (docs/EQUIPMENT.md)
      def appearance = @engine.appearance # looks, descriptions, identity, disguises, transformations (docs/APPEARANCE.md)
      def combat = @engine.combat # combat and projectiles (docs/COMBAT.md)
      def vehicles = @engine.vehicles # mounts, vehicles and mechanical entities (docs/VEHICLES.md)
      def parties = @engine.parties # parties: members, chat, rewards, loot, instance interfaces (docs/PARTIES.md)
      def notes = @engine.notes # boards, notes, letters, journals, written items (docs/NOTES.md)
      def extraction = @engine.extraction # deposits, extraction, regeneration, machines (docs/EXTRACTION.md)
      def territories = @engine.territories # territorial claims, sovereignty, policies (docs/TERRITORY.md)
      def warfare = @engine.warfare # factions, diplomacy, wars, objectives, supplies (docs/WARFARE.md)
      def construction = @engine.construction # blueprints, projects, structures, utilities (docs/CONSTRUCTION.md)
      def achievements = @engine.achievements # records, achievements, titles, leaderboards, hall of fame (docs/ACHIEVEMENTS.md)
      def properties = @engine.properties # property ownership, real estate, leases (docs/PROPERTY.md)
      def environs = @engine.environs # what places are like and do, swimming, flying, hulls, life support (docs/ENVIRONMENTS.md)
      def map = @engine.mapping # maps, places a character knows, routes, travel (docs/MAPPING.md)

      # Output laid out for one viewer (docs/PRESENTATION.md#formatting):
      # api.format(player).header("Bounty board"), .table(rows, headers: [...]),
      # .kv(pairs), .bar(v, max), .section(title, lines), .notice(:warning, text)...
      # In the viewer's theme, width, character set and screen-reader mode;
      # no colour codes to write by hand. Without a viewer: plain, 80 columns.
      def format(viewer = nil)
        viewer ? @engine.presentation.format_for(viewer) : Presentation::Format.plain(width: 80)
      end
      def weather(room) = @engine.environment&.weather(room) # the weather state where a room is ("clear", "storm"...)

      # Gathers from a resource node: checks what it asks and the season, gives the
      # actor the yield and starts regrowth. Returns the items.
      #
      # Raises ValidationError when the actor can't or nothing is left.
      def harvest(actor, node) = @engine.interactions.harvest(actor, node)

      # How much is left in a resource node (0 for anything else).
      def resource_left(node) = @engine.interactions.quantity(node)

      # Marks a place with a named condition (flooded, burning, ...). Saved, and
      # still there after a restart.
      #
      # scope::     "room:<id>", "area:<key>" or "zone:<key>".
      # intensity:: true, or a number.
      # seconds::   how long, in real time; nil for good.
      #
      # Raises ValidationError for a scope or name that isn't one.
      def set_condition(scope, name, intensity = true, seconds: nil)
        @engine.environment.set_condition(scope, name.to_s, intensity, seconds: seconds)
      end

      # How strong a condition is in a place; 0 when it isn't there.
      def condition_intensity(scope, name) = @engine.dynamics.intensity(scope, name)

      # -- timing ------------------------------------------------------------

      # Runs the block once, after so many seconds. Not saved: a restart forgets
      # it, a hot reboot too. Returns the task; engine.scheduler.cancel(task)
      # stops it.
      #
      # owner:: a name, so that a whole group can be cancelled together.
      def after(seconds, owner: nil, &block) = @engine.scheduler.after(seconds, owner: owner, name: "content.after", &block)

      # Runs the block again and again. In a pack's own file use the DSL's +every+
      # instead: it stops when the pack reloads. Not saved. Returns the task.
      #
      # Raises ArgumentError for an interval that isn't positive.
      def every(seconds, owner: nil, &block) = @engine.scheduler.every(seconds, owner: owner, name: "content.every", &block)

      # -- doing things by name (docs/LOGIC.md#from-ruby) ------------------------

      # Runs actions as data, the ones triggers and scripts have: all of them,
      # or none if one is refused. `actions` is one (a Hash) or a list.
      #
      #   api.act([{ take: "town:token" }, { money: { crowns: 20 } }], actor: character)
      #
      # actor, subject, target, item:: whom and what it is about.
      # room::   where (theirs, unless given).
      # data::   plain values for texts and conditions (%{event.name}).
      #
      # Raises ValidationError when an action isn't one or is refused; then
      # nothing of it has happened. Returns true.
      def act(actions, actor: nil, subject: nil, target: nil, item: nil, room: nil, data: {})
        @engine.logic.act(actions, actor: actor, subject: subject, target: target, item: item, room: room, data: data)
      end

      # Runs an action_script by its name. Raises as #act does.
      def run_script(name, actor: nil, subject: nil, target: nil, room: nil, data: {})
        act({ "script" => name.to_s }, actor: actor, subject: subject, target: target, room: room, data: data)
      end

      # Does a rule (or a condition as data) hold for somebody?
      def rule?(rule, entity, room: nil) = rule_check(rule, entity, room: room).first

      # The same with the reason: [true, nil] or [false, "being a member"].
      def rule_check(rule, entity, room: nil)
        cond = rule.is_a?(Hash) || rule.is_a?(Array) ? rule : { "rule" => rule.to_s }
        Gear::Conditions.check(@engine, entity, cond, room: room)
      end

      # An NPC, item, vehicle or character by its id; nil when there is none.
      def entity(id) = world.find(id.to_s)

      # What is in a room (or in a container, or carried), of one prototype if
      # one is given.
      def things_in(holder, proto: nil)
        list = holder.respond_to?(:contents) ? holder.contents : []
        proto ? list.select { |e| e.respond_to?(:proto_id) && e.proto_id == proto.to_s } : list.dup
      end

      # Puts somebody into a room, past doors and ways; those who see it are
      # told unless silent. Raises ValidationError in a fight.
      def move_to(actor, room, silent: false)
        act({ "move" => room.respond_to?(:id) ? room.id : room.to_s, "silent" => silent }, actor: actor)
      end

      # Gives (or with less than nothing takes) some of a resource. Raises
      # ValidationError when they have too little.
      def change_resource(entity, resource, amount) = act({ "resource" => resource.to_s, "add" => amount }, actor: entity)

      # Gives health back.
      def heal(entity, amount) = act({ "heal" => amount }, actor: entity)

      # Takes health outside of a fight. At none left the combat settings
      # decide what follows, as in a fight. text:: what they are told.
      def hurt(entity, amount, text: nil) = act({ "hurt" => amount, "text" => text }.compact, actor: entity)

      # Gives a combat state (stunned, blessed...), and ends one.
      def apply_state(entity, state, seconds: nil) = act({ "state" => state.to_s, "seconds" => seconds }.compact, actor: entity)
      def clear_state(entity, state) = act({ "clear_state" => state.to_s }, actor: entity)

      # Has somebody use an ability, by the rules of combat.
      def use_ability(entity, ability, on: nil) = act({ "perform" => ability.to_s, "on" => on ? "target" : nil }.compact, subject: entity, target: on)

      # Gives items of a prototype, or takes them. Raises ValidationError when
      # they have too few.
      def give_item(entity, proto, count: 1) = act({ "give" => proto.to_s, "count" => count }, actor: entity)
      def take_item(entity, proto, count: 1) = act({ "take" => proto.to_s, "count" => count }, actor: entity)

      # Opens, closes, locks or unlocks a way, both sides: api.door("town:gate/north", :open).
      def door(way, what) = act({ "door" => way.to_s, "do" => what.to_s })

      # Ends a named condition of a place (see #set_condition).
      def clear_condition(scope, name) = @engine.environment.clear_condition(scope, name.to_s)

      # Has an NPC begin its dialogue with a player.
      def start_dialogue(npc, character) = act({ "dialogue" => "subject" }, actor: character, subject: npc)

      # Takes up, completes or gives up a quest for somebody, by the quest's
      # own conditions. what:: :accept, :complete or :abandon.
      def quest(character, key, what = :accept) = act({ "quest" => key.to_s, "do" => what.to_s }, actor: character)

      # Publishes an event of the game's own. Triggers hear it as "custom:<name>",
      # handlers as :custom_event with :name and :data.
      def publish_event(name, data = {}, actor: nil, subject: nil, target: nil, room: nil)
        act({ "event" => name.to_s, "data" => data }, actor: actor, subject: subject, target: target, room: room)
      end

      # Starts a timer that is kept across restarts (a definition of its own:
      # the DSL's `timer`). owner:: for a timer of each entity. seconds::
      # another first time. One that runs already goes on. Returns its state.
      def start_timer(name, owner: nil, seconds: nil) = timer_command(name, "start", owner, seconds)
      def restart_timer(name, owner: nil, seconds: nil) = timer_command(name, "restart", owner, seconds)
      def stop_timer(name, owner: nil) = timer_command(name, "stop", owner)
      def suspend_timer(name, owner: nil) = timer_command(name, "suspend", owner)
      def resume_timer(name, owner: nil) = timer_command(name, "resume", owner)

      # What is known of a timer that was started ({"state", "remaining",
      # "runs", ...}); nil when it was not.
      def timer_state(name, owner: nil) = @engine.logic.timers.view(owner ? "#{name}@#{owner.id}" : name.to_s)

      # Switches a trigger on or off, as staff can. Saved.
      def enable_trigger(name, on = true)
        t = @engine.logic.trigger(name.to_s) or raise ValidationError, "there is no trigger #{name}"
        @engine.logic.switch!(t, on ? true : false)
        nil
      end

      def logic = @engine.logic # rules, triggers, scripts of actions, lasting timers (docs/LOGIC.md)

      private

      def of_kind(kind, priority, &) = kind || priority ? Presentation::MessageKinds.as(kind&.to_s || Presentation::MessageKinds.current, priority&.to_s, &) : yield

      def timer_command(name, what, owner, seconds = nil)
        @engine.logic.timers.command(name.to_s, what, owner: owner, seconds: seconds)
        timer_state(name, owner: owner)
      end

      def stringify(h) = h.to_h { |k, v| [k.to_s, v] }
    end
  end
end
