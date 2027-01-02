# frozen_string_literal: true

module YamiMUD
  # Rules, triggers, scripts of actions and lasting timers (1.1.9,
  # docs/LOGIC.md): what happens when something happens, as data.
  #
  #   rule           a condition with a name, for everything that asks one
  #   trigger        on an event, at something, if a condition holds: actions
  #   action_script  a list of actions with a name
  #   timer          a script or actions at a time, kept across restarts
  #
  # Nothing here is a second event system, scheduler or set of conditions:
  # triggers hear the EventBus, timers are tasks of the Scheduler, conditions
  # are Gear::Conditions, and every action calls the service that does the
  # same for a command. Definitions come from content packs (the DSL) and from
  # builders' records, which are checked and published like all others.
  module Logic
    # What a condition or an action is about: who did it, to what, where, and
    # what the event says. One for each run of a trigger, timer or script.
    class Context
      ROLES = %w[actor subject target item owner vehicle].freeze

      attr_reader :engine, :roles, :event, :data, :source, :near, :reach, :depth
      # [who, prototype] => how many of their things this run takes already
      attr_accessor :spoken
      attr_accessor :room, :budget, :dry, :trace, :stopped

      # source: "trigger x", "timer y"; near: the area key whose own names come
      # first; reach: how far the record it comes from may act (Logic::Reach, nil:
      # everywhere); data: what the event carries, plain values only.
      def initialize(engine, source:, actor: nil, subject: nil, target: nil, item: nil, room: nil, event: nil, data: nil, near: nil, reach: nil,
                     depth: 0, budget: nil, dry: false)
        @engine = engine
        @source = source
        @roles = { "actor" => actor, "subject" => subject, "target" => target, "item" => item }
        @room = room || place(actor) || place(subject) || place(target) || (subject if subject.is_a?(Room))
        @event = event
        @data = data || {}
        @near = near
        @reach = reach
        @depth = depth
        @budget = budget
        @dry = dry
        @spoken = {}
      end

      def place(e)
        return e if e.is_a?(Room)

        e.respond_to?(:room) ? e.room : nil
      end

      def actor = @roles["actor"]
      def subject = @roles["subject"]
      def target = @roles["target"]
      def item = @roles["item"]

      # Somebody or something by its role; "owner" and "vehicle" are found.
      def role(name)
        case name.to_s
        when "owner" then owner_of(subject) || owner_of(target)
        when "vehicle" then actor && @engine.vehicles.enabled? ? @engine.vehicles.vehicle_of(actor) : nil
        when "here", "room" then @room
        else @roles[name.to_s]
        end
      end

      def owner_of(e)
        return nil unless e

        cs = @engine.companions
        return cs.owner_of(e) if cs.enabled? && cs.companion?(e)
        return e.carrier if e.is_a?(Item) && e.respond_to?(:carrier)

        nil
      end

      # Another run that this one leads to (a script, a timer's action).
      def child(source, **with)
        self.class.new(@engine, source: source, actor: actor, subject: subject, target: target, item: item, room: @room, event: @event,
                                data: @data, near: @near, reach: @reach, depth: @depth + 1, budget: @budget, dry: @dry, **with).tap do |c|
          c.trace = @trace
          c.spoken = @spoken
        end
      end

      # Texts of builders: %{actor}, %{subject}, %{target}, %{item}, %{room},
      # %{event.x}. Names as they are; what is in them is no color code.
      PLACE = /%\{([a-z_]+(?:\.[a-z0-9_]+)?)\}/
      def text(template, viewer: nil)
        template.to_s.gsub(PLACE) do
          key = Regexp.last_match(1)
          next ANSI.escape(@data[key.delete_prefix("event.")].to_s) if key.start_with?("event.")
          next ANSI.escape(@room&.name.to_s) if key == "room"

          e = role(key)
          e ? word(e, viewer) : "something"
        end
      end

      def word(e, viewer)
        return ANSI.escape(e.name.to_s) unless e.is_a?(Character) && viewer

        e.respond_to?(:pn) ? e.pn : ANSI.escape(e.name)
      end

      # While a condition is asked, it can ask about this run
      # ({"subject": ...}, {"event": ...}): Logic::Checks.
      def asking
        was = Thread.current[:yamimud_logic]
        Thread.current[:yamimud_logic] = self
        yield
      ensure
        Thread.current[:yamimud_logic] = was
      end

      def self.current = Thread.current[:yamimud_logic]

      # [met, why] of a condition for whoever did it (or the subject, if nobody did).
      def check(cond, entity: actor || subject)
        asking { Gear::Conditions.check(@engine, entity.is_a?(Room) ? nil : entity, cond, room: @room) }
      end

      # For the journal of runs: names, never what somebody wrote.
      def to_h
        { "source" => @source, "actor" => name_of(actor), "subject" => name_of(subject), "target" => name_of(target), "room" => @room&.id }.compact
      end

      def name_of(e)
        return nil unless e

        e.is_a?(Character) ? e.name : (e.respond_to?(:id) ? e.id : e.to_s)
      end
    end
  end
end
