# frozen_string_literal: true

module YamiMUD
  module Presentation
    # What kind of message a text is (1.1.9, docs/PRESENTATION.md#kinds-of-messages):
    # combat, movement, quests... A player can hide kinds they don't want or
    # have each line named; clients are told the kind over GMCP; the web client
    # sorts by it. On Telnet everything stays one stream in the order it happens.
    #
    # Most text needs no mark of its own: what a command says has the kind of
    # the command, and what a system says by itself has the kind of the system
    # (OWNERS, TASKS). MessageKinds.as marks anything else:
    #
    #   MessageKinds.as("environment", "high") { character.send_text("You are running out of air.") }
    #
    # Everything is sent on the game loop, one thing after the other, so the
    # kind of the moment is kept here and not passed through every method.
    module MessageKinds
      Category = Struct.new(:id, :name, :doc, :priority, :hides, :color, :pack) do
        def to_h = { "id" => id, "name" => name, "doc" => doc, "priority" => priority, "hides" => hides, "color" => color, "pack" => pack }.compact
      end

      PRIORITIES = %w[low normal high urgent].freeze
      # hides: may a player hide it? (Nobody misses a tell, a warning of the
      # server or an administrator by a setting made long ago.)
      LIST = [
        ["communication", "Communication", "what people say, tell and write", "normal", false],
        ["combat", "Combat", "fights", "normal", true],
        ["movement", "Movement", "who comes and goes", "low", true],
        ["environment", "Environment", "weather, time and what places do", "low", true],
        ["exploration", "Exploration", "places, maps and routes", "normal", true],
        ["resources", "Resources", "health, energy and the like, and what is taken from deposits", "normal", true],
        ["equipment", "Equipment", "what is worn, wielded, made and improved", "normal", true],
        ["inventory", "Inventory", "things picked up, dropped and given", "normal", true],
        ["abilities", "Abilities", "techniques and how they are used", "normal", true],
        ["effects", "Effects", "looks, transformations and effects that begin and end", "low", true],
        ["progression", "Progression", "proficiencies, ranks and achievements", "normal", true],
        ["quests", "Quests", "quests and what they ask for", "normal", true],
        ["companions", "Companions", "companions and what they do", "normal", true],
        ["vehicles", "Vehicles", "mounts, vehicles and machines", "normal", true],
        ["economy", "Economy", "money, trade, contracts and businesses", "normal", true],
        ["factions", "Factions", "factions, wars and standing", "normal", true],
        ["territory", "Territory", "land, property and construction", "normal", true],
        ["system", "System", "the server itself", "high", false],
        ["administration", "Administration", "what staff commands say", "normal", false]
      ].freeze
      BUILTIN = LIST.to_h { |id, name, doc, pri, hides| [id, Category.new(id, name, doc, pri, hides)] }.freeze

      # Who speaks when no command was given: the owner of an event's handler
      # or of a task => the kind.
      OWNERS = {
        combat: "combat", gear: "equipment", gear_unique: "equipment", rpg: "progression", skills: "progression", vehicles: "vehicles", appearance: "effects",
        territory: "territory", property: "territory", property_held: "territory", construction: "territory", warfare: "factions", mapping: "exploration",
        economy: "economy", economy_tolls: "economy", economy_trade: "economy", economy_production: "economy", economy_markets: "economy",
        achievements: "progression", companions: "companions", extraction: "resources", parties: "communication", notes: "communication", environs: "environment", gameplay: "quests"
      }.freeze
      TASKS = {
        "environment" => "environment", "game" => "environment", "env" => "environment", "condition" => "environment", "event" => "environment", "timer" => "environment",
        "companion" => "companions", "vehicle" => "vehicles", "vessel" => "vehicles", "drive" => "vehicles", "turn" => "vehicles", "craft" => "equipment", "walk" => "movement",
        "route" => "movement", "ai" => "movement", "travel" => "exploration", "shutdown" => "system", "deployment" => "system"
      }.freeze
      # A command's own category => the kind of what it says.
      COMMANDS = {
        "admin" => "administration", "staff" => "administration", "building" => "administration", "world" => "administration", "communication" => "communication", "combat" => "combat",
        "movement" => "movement", "information" => "exploration", "objects" => "inventory", "equipment" => "equipment", "advancement" => "equipment", "crafting" => "equipment",
        "character" => "progression", "statistics" => "progression", "resources" => "resources", "extraction" => "resources", "economy" => "economy", "gameplay" => "economy",
        "companions" => "companions", "vehicles" => "vehicles", "territory" => "territory", "property" => "territory", "construction" => "territory", "warfare" => "factions",
        "appearance" => "effects", "effects" => "effects", "interaction" => "exploration", "general" => "system"
      }.freeze

      # The marks of lines for the web client (Session#tagged) => the kind they are.
      MARKS = { "chat" => "communication", "combat" => "combat", "staff" => "administration", "system" => "system" }.freeze

      class << self
        # The kind of what is being said, and how much it matters (nil: as its
        # kind usually does).
        attr_reader :current, :priority

        def as(kind, priority = nil)
          was = @current
          was_p = @priority
          @current = kind
          @priority = priority
          begin
            yield
          ensure
            @current = was
            @priority = was_p
          end
        end

        # Somebody asked for what is said (a command of theirs): it is never
        # left out, whatever its kind.
        def answering(character)
          was = @asked
          @asked = character
          begin
            yield
          ensure
            @asked = was
          end
        end

        # What the web client is told of a line: nothing that it knows from the
        # line's own mark, nor that it matters as much as usual.
        def short(meta, tag)
          return tag || {} unless meta

          out = tag.nil? ? {} : tag.dup
          out["cat"] = meta["cat"] unless tag && MARKS[tag["c"]] == meta["cat"]
          out["p"] = meta["p"] unless meta["p"] == "normal"
          out
        end

        def asked?(character) = @asked.equal?(character)

        def of_owner(owner) = owner.is_a?(Symbol) ? OWNERS[owner] : nil
        def of_task(task) = of_owner(task.owner) || (task.name && TASKS[task.name[/\A[a-z]+/i]])
        def of_command(command) = COMMANDS[command.category]
      end

      # The kinds there are, and what each player wants of them
      # (presentation.messages).
      class Kinds
        SETTING = "messages"

        def initialize(presentation)
          @p = presentation
          @engine = presentation.engine
        end

        # (packs have changed)
        def changed! = @all = nil

        def all
          @all ||= BUILTIN.merge(@engine.content.all(:message_category).to_h { |d| [d.id.to_s, of_pack(d)] })
        end

        def of_pack(d)
          pri = (d[:priority] || "normal").to_s
          Category.new(d.id.to_s, (d[:name] || d.id.to_s.tr("_", " ").capitalize).to_s, d[:doc].to_s, PRIORITIES.include?(pri) ? pri : "normal", d[:hide] != false, d[:color]&.to_s, d.pack)
        end

        def [](id) = all[id.to_s]
        def find(word) = self[word = word.to_s.downcase] || all.values.find { |c| c.name.downcase == word } || (l = all.values.select { |c| c.id.start_with?(word) }; l.first if l.size == 1)

        def prefs(char) = (char.setting(SETTING) || {})

        def set!(char, **changes)
          h = { "hide" => Array(prefs(char)["hide"]), "marks" => prefs(char)["marks"] }.merge(changes.transform_keys(&:to_s))
          h["hide"] = h["hide"].uniq
          h.delete_if { |_, v| v.nil? || v == [] || v == false }
          char.set_setting(SETTING, h.empty? ? nil : h)
        end

        # Is this left out for them? Never an answer to what they typed, never
        # what matters more than usual.
        def hidden?(char, kind, priority)
          list = (char.setting(SETTING) || return)["hide"]
          return false if list.nil? || !list.include?(kind)

          c = self[kind]
          c && c.hides && !%w[high urgent].include?(priority || c.priority) && !MessageKinds.asked?(char)
        end

        # A text as they get it: "[Combat] " before its first line for those who
        # have it read to them, and the color of its kind if it has none of its
        # own (presentation.message_colors, or the pack's).
        def dress(char, kind, text)
          return text if MessageKinds.asked?(char) # (they know what they typed)

          c = self[kind] or return text
          marks = (char.setting(SETTING) || {})["marks"]
          role = color(c)
          return text unless marks || role

          theme = @p.theme_of(char)
          text = "#{theme[role]}#{text}{x}" if role && !text.include?("{")
          return text unless marks

          lead = text[/\A\n+/].to_s
          "#{lead}#{theme['label']}[#{c.name}]{x} #{text[lead.size..]}"
        end

        # The theme's role for a kind, if it has one.
        def color(c)
          own = (@p.config("message_colors") || {})[c.id] || c.color
          own && Theme::ROLES.key?(own.to_s) ? own.to_s : nil
        end

        # What a client is told of a message.
        def meta(kind, priority)
          c = self[kind]
          { "cat" => kind, "p" => priority || c&.priority || "normal" }
        end
      end
    end
  end
end
