# frozen_string_literal: true

module YamiMUD
  module Logic
    # Content-pack DSL for rules, triggers, scripts and timers (mixed into
    # Content::PackContext; docs/LOGIC.md):
    #
    #   rule :trusted_guest, when: { any: [{ flag: "member" }, { faction: "guild", min: 100 }] }, why: "being a member"
    #   trigger :door_bell, on: :enter, attach: "room:house:porch", do: [{ echo: "A bell rings inside.", room: "house:hall" }], cooldown: 30
    #   trigger :gate, on: :before_move, attach: "exit:house:porch/north", when: { rule: "trusted_guest" }, refuse: true, failure: "The gate stays shut."
    #   action_script :open_up, do: [{ door: "house:porch/north", do: "open" }]
    #   timer :closing_time, every: "1h", script: :open_up, downtime: :skip
    #
    # A block instead of (or after) the declared actions is trusted Ruby:
    #
    #   trigger(:count, on: :enter, attach: "room:house:hall") { |run, api| api.tell(run.actor, "You are number #{run.data["trigger_count"]}.") }
    #
    # trigger_action adds an action that builders may use by its name:
    #
    #   trigger_action(:confetti, doc: "throws confetti") { |run, value, api| api.broadcast(run.room, "Confetti!") }
    module PackDSL
      Schema::KINDS.each do |type|
        define_method(type) do |id, **attrs, &block|
          logic_define(type, id, attrs, block)
        end
      end

      # args: what its value has to be (:text, :number, :proto, :room, :json or :any); opts: names and explanations of
      # what may stand beside it; level: :admin if only administrators may use it.
      def trigger_action(name, doc: "", args: :any, opts: {}, level: :build, &block)
        raise ContentError, "#{pack_name}: trigger_action #{name} needs a block" unless block
        raise ContentError, "#{pack_name}: trigger_action #{name} is an action of the engine" if Actions::SPECS.key?(name.to_s)

        d = define(:trigger_action, name, doc: doc, args: args, opts: opts, level: level)
        d.hooks[:run] = block
        d
      end

      private

      # (the loader: actions of the packs before this one)
      def trigger_actions_known=(definitions)
        @known_trigger_actions = definitions.to_h { |d| [d.id.to_s, spec_of(d)] }
      end

      def spec_of(d) = Actions::Spec.new(name: d.id.to_s, args: d[:args], opts: (d[:opts] || {}).transform_keys(&:to_s), level: d[:level], pack: d.pack)

      def logic_define(type, id, attrs, block)
        raise ContentError, "#{pack_name}: #{type} #{id} takes no block" if block && !%w[trigger timer].include?(type)

        attrs[:attach] = Array(attrs[:attach]) if attrs.key?(:attach)
        data = Schema.check!(type, Schema.coerce(type, Gear.json_value(attrs, "#{type} #{id}")), custom: trigger_actions_known, code: !block.nil?)
        d = define(type.to_sym, id, **data.transform_keys(&:to_sym))
        d.hooks[:run] = block if block
        d
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{type} #{id}: #{e.message}"
      end

      # Actions of this pack and, at the time it loads, of those before it.
      def trigger_actions_known
        own = @definitions.select { |d| d.kind == :trigger_action }.to_h { |d| [d.id.to_s, spec_of(d)] }
        (@known_trigger_actions || {}).merge(own)
      end
    end
  end
end
