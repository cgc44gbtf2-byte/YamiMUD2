# frozen_string_literal: true

module YamiMUD
  module Logic
    # What can be wrong with rules, triggers, scripts and timers
    # (docs/LOGIC.md#validation): used by the validator of areas, drafts and
    # packs, by --check-content and by the import of content.
    #
    # Findings are [severity, message], as Mapping::Checks has them.
    class Checker
      def initialize(engine, also: {})
        @engine = engine
        @also = also.values
      end

      # An area or a draft of it: its own records, and what its rooms and
      # prototypes name.
      def area(area)
        mine = (area.records || {}).any? { |type, h| RECORD_TYPES.key?(type.to_s) && h.is_a?(Hash) && !h.empty? }
        reg = mine || hangs?(area) ? Registry.new(@engine.content, @engine.world, areas: [area] + @also.reject { |a| a.key == area.key }) : nil
        return [] unless reg

        out = found(reg).filter_map { |sev, origin, m| [sev, m] if origin == "area:#{area.key}" }
        area.rooms.each_value { |r| names(out, reg, r.id, r[System::HANG], area.key) }
        area.prototypes.each_value { |p| names(out, reg, p.id, p.data.dig("props", System::HANG), area.key) }
        out
      end

      # Global and zone records of a geography or a draft of it.
      def geography(geo)
        found(Registry.new(@engine.content, @engine.world, geo: geo)).filter_map { |sev, origin, m| [sev, "#{origin}: #{m}"] if origin == "global" || origin.start_with?("zone:") }
      end

      # What content packs define.
      def packs = found(@engine.logic.defs).filter_map { |sev, origin, m| [sev, "#{origin} #{m}"] if origin.start_with?("pack:") }

      private

      # What a registry says of itself, conditions that nobody knows, and
      # triggers that are nowhere.
      def found(reg)
        named = nil
        nowhere = reg.all("trigger").each_value.select { |t| Array(t["attach"]).empty? }.filter_map do |t|
          named ||= given
          ["note", t.origin, "trigger #{t.id}: it is at no place (attach), and no room or prototype names it; for everywhere write attach: world"] unless named.include?(t.key) || named.include?(t.id)
        end
        reg.findings + reg.unknown_conditions(YamiMUD::Gear::Conditions.keys(@engine)) + nowhere
      end

      # Names that rooms and prototypes give (in their properties).
      def given
        areas = @engine.world.areas.merge(@also.to_h { |a| [a.key, a] })
        areas.each_value.flat_map do |a|
          a.rooms.each_value.flat_map { |r| Array(r[System::HANG]) + r.items.flat_map { |i| Array(i[System::HANG]) } } + a.prototypes.each_value.flat_map { |p| Array(p.data.dig("props", System::HANG)) }
        end.to_set
      end

      def hangs?(area) = area.rooms.any? { |_, r| r[System::HANG] } || area.prototypes.any? { |_, p| p.data.dig("props", System::HANG) }

      def names(out, reg, id, list, near)
        return if list.nil?
        return out << ["error", "#{id}: props.triggers is a list of names"] unless list.is_a?(Array)

        list.each do |k|
          t = reg.get("trigger", k, near: near)
          out << (t ? ["warning", "#{id}: the trigger #{k} has places of its own (attach) and is not given to things"] : ["warning", "#{id}: there is no trigger #{k}"]) if t.nil? || !Array(t["attach"]).empty?
        end
      end
    end
  end
end
