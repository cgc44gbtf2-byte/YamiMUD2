# frozen_string_literal: true

module YamiMUD
  class Engine
    # Many systems keep a note about a player, a connection, an item or an
    # area for a while: what a client was last sent, what somebody wears,
    # how a map was drawn. Most of it is dropped when its owner goes. Some
    # of it is asked for once more after that (a last look at somebody who
    # is leaving) and would then stay for as long as the server runs, and
    # everything it refers to with it.
    #
    # Once a minute every system is asked to go through such notes
    # (`tidy(sweep)`) and to drop what belongs to somebody who is gone. Only
    # notes that can be worked out again belong there: never saved data, and
    # nothing that still has a task running.
    module Housekeeping
      EVERY = 60.0
      SYSTEMS = %i[world rpg gear combat autotech vehicles environs mapping economy appearance companions parties notes
                   extraction territories properties warfare construction achievements interactions logic webui].freeze

      # What a system's `tidy` is given.
      class Sweep
        attr_reader :dropped

        def initialize(engine)
          @engine = engine
          @dropped = 0
        end

        # Stores keyed by the thing itself: a session, a character, an NPC,
        # an item, a vehicle, a room.
        def things(*stores)
          stores.each { |h| drop(h) { |k, _| gone?(k) } }
        end

        # Stores keyed by the id of something in the world (or by an array
        # that begins with it).
        def ids(*stores)
          world = @engine.world or return
          stores.each { |h| drop(h) { |k, _| world.find(k.is_a?(Array) ? k[0] : k).nil? } }
        end

        # Stores keyed by an area's key.
        def areas(*stores)
          world = @engine.world or return
          stores.each { |h| drop(h) { |k, _| !world.areas.key?(k) } }
        end

        # Anything else: the block says what goes.
        def drop(store, &)
          return if store.nil? || store.empty?

          before = store.size
          store.delete_if(&)
          @dropped += before - store.size
        end

        # What a system dropped by itself.
        def count(number) = (@dropped += number)

        def gone?(thing)
          return thing.world.nil? if thing.is_a?(Entity)

          thing.respond_to?(:closed?) && thing.closed? # (a session, a connection)
        end
      end

      # Goes through every system's notes now. How many were dropped.
      def tidy_up!
        sweep = Sweep.new(self)
        @scheduler.tidy(sweep)
        SYSTEMS.each do |name|
          system = instance_variable_get(:"@#{name}") # (one that was never used has nothing)
          YamiMUD.best_effort("housekeeping: #{name}") { system.tidy(sweep) } if system.respond_to?(:tidy)
        end
        @metrics.increment("housekeeping.dropped", sweep.dropped) if sweep.dropped.positive?
        sweep.dropped
      end
    end
  end
end
