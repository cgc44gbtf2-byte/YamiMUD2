# frozen_string_literal: true

module YamiMUD
  module Exchange
    # Takes a document in: first a plan (what is new, what is the same, what
    # is here already and different, whether all of it is valid together),
    # then, if it is wanted, all of it in one step. Nothing in between: either
    # everything is there afterwards or nothing has changed.
    class Importer
      CONFLICTS = %w[stop skip replace].freeze

      # One thing of the document: {"what": "area mill", "state": "new" | "same" | "changed", "changes": [...]}
      Plan = Struct.new(:doc, :items, :areas, :geo, :errors, :warnings, :notes, :conflicts, :on_conflict, :versions, keyword_init: true) do
        def ok? = errors.empty? && (conflicts.empty? || on_conflict != "stop")
        def changes? = !areas.empty? || !geo.nil?

        def to_h
          { "name" => doc["name"], "made" => doc["made"], "game" => doc["game"], "summary" => Bundle.summary(doc["content"]), "items" => items, "errors" => errors.first(200), "warnings" => warnings.first(200),
            "notes" => notes.first(100), "conflicts" => conflicts, "on_conflict" => on_conflict, "ok" => ok?, "changes" => changes? }.compact
        end
      end

      def initialize(engine)
        @engine = engine
        @world = engine.world
        @ws = engine.workspace
      end

      # names: {"mill" => "mill2"}; on_conflict: what becomes of things that
      # are here already and different. Changes nothing. Sliced inside a job.
      def plan(doc, names: {}, on_conflict: "stop", by: nil)
        raise ValidationError, "conflicts: #{CONFLICTS.join(', ')}" unless CONFLICTS.include?(on_conflict.to_s)

        Bundle.check!(doc)
        doc = Bundle.remap(doc, names)
        p = Plan.new(doc: doc, items: [], areas: {}, geo: nil, errors: [], warnings: [], notes: [], conflicts: [], on_conflict: on_conflict.to_s, versions: {})
        needs(p)
        geography(p)
        whole(p, by)
        parts(p)
        check(p)
        remember(p)
        p
      end

      # Everything of a plan at once. Raises ValidationError, with nothing
      # changed, if it cannot be done. Returns what #undo! needs.
      def apply!(plan, by:)
        raise ValidationError, "this cannot be taken in:\n  #{(plan.errors + plan.conflicts.map { |c| "#{c} is here already and different" }).first(20).join("\n  ")}" unless plan.ok?
        raise ValidationError, "there is nothing new in it" unless plan.changes?

        moved!(plan)
        before = { "areas" => {}, "geo" => nil }
        olds = plan.areas.keys.to_h { |k| [k, (l = @world.areas[k]) && World::Publishing.detached_area(JSON.parse(l.definition_json))] }
        old_geo = @world.geography.copy
        begin
          if plan.geo
            @ws.checkpoint_geo(by: by, message: "before the import of #{plan.doc['name']}")
            before["geo"] = @ws.revisions(World::GEO_KEY).last["n"]
            @ws.install_import_geo(plan.geo, by: by, message: "import: #{plan.doc['name']}")
          end
          @ws.install_imports(plan.areas, before["areas"], by: by, message: "import: #{plan.doc['name']}")
        rescue StandardError => e
          back!(olds, plan.geo && old_geo, by)
          raise e if e.is_a?(ValidationError)

          Log.exception(e, "importing #{plan.doc['name']}")
          raise ValidationError, "the import failed and everything was put back (#{e.message[0, 200]})"
        end
        @engine.world_definitions_changed
        before
      end

      # As it was before an import: {"areas" => {key => revision or nil (it was new)}, "geo" => revision}.
      def undo!(before, by:)
        before["areas"].each { |key, n| raise ValidationError, "the revision #{n} of #{key} is no longer kept" if n && @ws.revision_doc(key, n).nil? }
        raise ValidationError, "the revision #{before['geo']} of the geography is no longer kept" if before["geo"] && @ws.revision_doc(World::GEO_KEY, before["geo"]).nil?

        target = @world.room(@engine.config["game.start_room"])
        before["areas"].each do |key, n|
          if n then @ws.rollback(key, n, by: by, force: true, fallback: target)
          elsif @world.areas[key] && !target&.area.equal?(@world.areas[key]) then @world.delete_area(key, target: target)
          end
        end
        @ws.rollback_geo(before["geo"], by: by, force: true) if before["geo"]
        @engine.world_definitions_changed
      end

      private

      def item(plan, what, old, new, &diff)
        state = if old.nil? then "new"
                elsif Bundle.sorted(old) == Bundle.sorted(new) then "same"
                else "changed"
                end
        plan.items << { "what" => what, "state" => state, "changes" => state == "changed" ? (diff ? diff.call : fields(old, new)).first(40) : nil }.compact
        return true if state == "new"
        return false if state == "same"

        plan.conflicts << what
        plan.on_conflict != "skip"
      end

      def fields(old, new) = (old.keys | new.keys).reject { |k| Bundle.sorted(old[k]) == Bundle.sorted(new[k]) }

      # -- what it needs --------------------------------------------------------------------------------

      def needs(plan)
        r = plan.doc["requires"]
        return unless r.is_a?(Hash)

        if (m = r["engine"].to_s.match(/>=\s*(\d+\.\d+\.\d+)/)) && Gem::Version.new(m[1]) > Gem::Version.new(VERSION)
          plan.errors << "it needs YamiMUD #{m[1]} or later (this is #{VERSION})"
        end
        gone = Array(r["packs"]).map(&:to_s) - @engine.loader.loaded.keys.map(&:to_s)
        plan.warnings << "it was made with content packs that are not loaded here: #{gone.join(', ')}" unless gone.empty?
        mine = Array(plan.doc.dig("content", "areas")).map { |a| a["key"] }
        refs = Array(r["refs"]).grep(String).map { |x| (plan.doc["renamed"] || {}).then { |n| a, b = x.split(":", 2); n.key?(a) ? "#{n[a]}:#{b}" : x } }
        lost = refs.reject { |x| mine.include?(x.split(":").first) || @world.room(x) || @world.prototype(x) }
        plan.warnings << "it names things that are not here: #{lost.first(10).join(', ')}#{" and #{lost.size - 10} more" if lost.size > 10}" unless lost.empty?
        Array(plan.doc["left_out"]).first(50).each { |t| plan.notes << "not in the file: #{t}" }
      end

      # -- zones, terrains, global records --------------------------------------------------------------

      def geography(plan)
        c = plan.doc["content"]
        live = @world.geography.to_h
        geo = JSON.parse(JSON.generate(live))
        touched = false
        Array(c["zones"]).each do |z|
          own = z.except(*Bundle::PRIVATE["zone"])
          old = Array(geo["zones"]).find { |x| x["key"] == z["key"] }
          next unless item(plan, "zone #{z['key']}", old&.except(*Bundle::PRIVATE["zone"]), own)

          geo["zones"] = (Array(geo["zones"]) - [old].compact) + [own.merge(old ? old.slice(*Bundle::PRIVATE["zone"]) : {})]
          touched = true
        end
        (c["terrains"] || {}).each do |id, t|
          old = @world.geography.terrains[id]
          next unless item(plan, "terrain #{id}", old, t)

          (geo["terrains"] ||= {})[id] = t
          touched = true
        end
        (c["records"] || {}).each do |type, list|
          next plan.errors << "records of an unknown kind: #{type} (a content pack may be missing)" unless Records.type?(type) && list.is_a?(Hash)

          list.each do |id, rec|
            new = Records.check(type, rec)
            next unless item(plan, "#{type} #{id}", @world.geography.records[type]&.[](id), new)

            ((geo["records"] ||= {})[type] ||= {})[id] = new
            touched = true
            plan.notes << "#{type} #{id} takes the place of the one of the pack #{@engine.content.get(type.to_sym, id).pack}" if @engine.content.get(type.to_sym, id)
          rescue ValidationError => e
            plan.errors << "#{type} #{id}: #{e.message}"
          end
        end
        plan.geo = Geography.detached(geo, levels: @world.geography.levels) if touched
      rescue ValidationError => e
        plan.errors << "zones: #{e.message}"
      end

      # -- areas ----------------------------------------------------------------------------------------

      def whole(plan, by)
        Array(plan.doc.dig("content", "areas")).each do |doc|
          Jobs.checkpoint
          key = doc["key"]
          live = @world.areas[key]
          old = live && JSON.parse(live.definition_json).except(*Bundle::PRIVATE["area"])
          area = World::Publishing.detached_area(doc.merge("builders" => live ? live.builders : [by.to_s.downcase].reject(&:empty?)))
          new = JSON.parse(JSON.generate(area.to_h)).except(*Bundle::PRIVATE["area"])
          next unless item(plan, "area #{key}", old, new) { Building::Workspace.diff(old, new) }

          plan.areas[key] = area
        rescue ValidationError, KeyError, TypeError, NoMethodError, ArgumentError => e
          plan.errors << "area #{key}: #{e.message[0, 200]}"
        end
      end

      # Single rooms, prototypes and records join the area they belong to.
      def parts(plan)
        Array(plan.doc.dig("content", "parts")).each do |part|
          key = part["area"]
          live = @world.areas[key]
          doc = plan.areas[key] ? JSON.parse(JSON.generate(plan.areas[key].to_h)) : (live ? JSON.parse(live.definition_json) : { "key" => key, "name" => part["name"] || key.capitalize })
          touched = false
          { "rooms" => "room", "prototypes" => "prototype" }.each do |list, word|
            Array(part[list]).each do |x|
              raise ValidationError, "a #{word} without an id" unless x.is_a?(Hash) && ID.ref?(x["id"])
              raise ValidationError, "#{word} #{x['id']} does not belong to #{key}" unless x["id"].start_with?("#{key}:")

              old = Array(doc[list]).find { |o| o["id"] == x["id"] }
              next unless item(plan, "#{word} #{x['id']}", old, x) { Attributes.changed_fields(old, x) }

              doc[list] = (Array(doc[list]) - [old].compact) + [x]
              touched = true
            end
          end
          (part["records"] || {}).each do |type, recs|
            next plan.errors << "records of an unknown kind: #{type} (a content pack may be missing)" unless Records.type?(type)

            recs.each do |id, rec|
              new = Records.check(type, rec)
              next unless item(plan, "#{type} #{key}:#{id}", doc.dig("records", type, id), new)

              ((doc["records"] ||= {})[type] ||= {})[id] = new
              touched = true
            end
          end
          plan.areas[key] = World::Publishing.detached_area(doc) if touched
        rescue ValidationError, KeyError, TypeError, NoMethodError, ArgumentError => e
          plan.errors << "parts of #{key}: #{e.message[0, 200]}"
        end
      end

      # All of it together, as it would be afterwards.
      def check(plan)
        v = Building::Validator.new(@engine, also: plan.areas, geo: plan.geo)
        if plan.geo
          r = v.validate_geography(plan.geo)
          note(plan, r, "")
        end
        plan.areas.each do |key, area|
          note(plan, v.validate(area), "#{key}: ")
          Jobs.checkpoint
        end
      end

      def note(plan, report, where)
        plan.errors.concat(report.errors.map { |m| "#{where}#{m}" })
        plan.warnings.concat(report.warnings.map { |m| "#{where}#{m}" })
        plan.notes.concat(Array(report.infos).map { |m| "#{where}#{m}" })
      end

      # What the plan was made on: if somebody builds there meanwhile, it is
      # made again.
      def remember(plan)
        plan.versions = plan.areas.keys.to_h { |k| [k, @world.areas[k]&.def_version] }.merge("" => @world.geography.def_version)
        plan.areas.each_key { |k| plan.errors << "#{k} has a draft that is not published: publish or discard it first" if @ws.draft(k) }
        plan.errors << "the geography has a draft that is not published: publish or discard it first" if plan.geo && @ws.geo_draft
      end

      def moved!(plan)
        now = plan.areas.keys.to_h { |k| [k, @world.areas[k]&.def_version] }.merge("" => @world.geography.def_version)
        raise ValidationError, "the world was changed since this was looked at; look again" unless now == plan.versions
      end

      def back!(olds, geo, by)
        target = @world.room(@engine.config["game.start_room"])
        olds.each do |key, old|
          next if key.nil?

          if old then @world.apply_area(old, fallback: target)
          elsif @world.areas[key] then @world.delete_area(key, target: target)
          end
        end
        @ws.install_import_geo(geo, by: by, message: "import taken back") if geo
        @engine.world_definitions_changed
      end
    end
  end
end
