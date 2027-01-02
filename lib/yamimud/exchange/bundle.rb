# frozen_string_literal: true

module YamiMUD
  # World content as one file that another game can take in (1.1.9,
  # docs/EXCHANGE.md): areas, zones, rooms, prototypes and every kind of
  # record, as JSON or YAML. Data only: no code, no accounts, no characters,
  # nothing of what players own or write.
  module Exchange
    FORMAT = "yamimud-content"
    SCHEMA = 1
    MAX_BYTES = 64 * 1024 * 1024
    MAX_NESTING = 64

    # The document and what can be done with it before anything is taken in.
    #
    #   {"format", "schema", "name", "description", "version", "engine", "made", "game",
    #    "requires": {"engine", "packs": [...], "refs": [...]},
    #    "content": {"zones": [...], "terrains": {...}, "records": {type => {id => {...}}},
    #                "areas": [whole areas], "parts": [{"area", "name", "rooms", "prototypes", "resets", "records"}]},
    #    "left_out": ["..."], "checksum"}
    module Bundle
      # (names of accounts, and numbers that count changes in one game)
      PRIVATE = { "area" => %w[builders version next_id], "zone" => %w[owners], "geography" => %w[version format levels] }.freeze

      module_function

      # Of the content alone, whatever order its keys are in.
      def checksum(content) = Digest::SHA256.hexdigest(JSON.generate(sorted(content)))

      def sorted(v)
        case v
        when Hash then v.sort_by { |k, _| k.to_s }.to_h { |k, x| [k.to_s, sorted(x)] }
        when Array then v.map { |x| sorted(x) }
        else v
        end
      end

      def dump(doc, format = "json")
        case format.to_s
        when "json" then "#{JSON.pretty_generate(doc)}\n"
        when "yaml", "yml" then YAML.dump(doc)
        else raise ValidationError, "the format is json or yaml"
        end
      end

      # Text to a checked document. YAML is read as plain data: no objects, no
      # references.
      def parse(text)
        text = text.to_s.dup.force_encoding(Encoding::UTF_8)
        raise ValidationError, "the file is too large (at most #{MAX_BYTES / 1_048_576} MB)" if text.bytesize > MAX_BYTES
        raise ValidationError, "the file is not UTF-8 text" unless text.valid_encoding?

        doc = text.lstrip.start_with?("{") ? JSON.parse(text, max_nesting: MAX_NESTING) : YAML.safe_load(text, permitted_classes: [], permitted_symbols: [], aliases: false)
        check!(doc)
      rescue JSON::ParserError, JSON::NestingError, Psych::Exception => e
        raise ValidationError, "the file cannot be read: #{e.message[0, 200]}"
      rescue SystemStackError
        raise ValidationError, "the file is nested too deeply"
      end

      def check!(doc)
        raise ValidationError, "this is not exported content (format: #{FORMAT})" unless doc.is_a?(Hash) && doc["format"] == FORMAT
        raise ValidationError, "the schema is not a number" unless doc["schema"].is_a?(Integer)
        raise ValidationError, "this file has schema #{doc['schema']}; this engine reads up to #{SCHEMA}. Update the engine first." if doc["schema"] > SCHEMA || doc["schema"] < 1

        c = doc["content"]
        raise ValidationError, "the file has no content" unless c.is_a?(Hash)

        plain!(c)
        shape!(c)
        raise ValidationError, "the content does not match its checksum: the file is damaged, or was changed by hand (then remove the checksum)" if doc["checksum"] && doc["checksum"] != checksum(c)

        doc
      end

      LISTS = { "zones" => Array, "areas" => Array, "parts" => Array, "terrains" => Hash, "records" => Hash }.freeze

      def shape!(c)
        bad = c.keys - LISTS.keys
        raise ValidationError, "content: unknown #{bad.join(', ')} (known: #{LISTS.keys.join(', ')})" unless bad.empty?

        LISTS.each { |k, type| raise ValidationError, "content.#{k} is #{type == Array ? 'a list' : 'an object'}" unless c[k].nil? || c[k].is_a?(type) }
        %w[zones areas parts].each do |k|
          Array(c[k]).each do |x|
            key = x.is_a?(Hash) ? x[k == "parts" ? "area" : "key"] : nil
            raise ValidationError, "content.#{k}: an entry without a proper key" unless ID.key?(key)
          end
        end
        raise ValidationError, "'#{World::GEO_KEY}' is no name for an area" if Array(c["areas"]).any? { |a| a["key"] == World::GEO_KEY }
      end

      def plain!(v, depth = 0)
        raise ValidationError, "the content is nested too deeply" if depth > MAX_NESTING

        case v
        when Hash
          v.each do |k, x|
            raise ValidationError, "every key has to be text (got #{k.inspect[0, 40]})" unless k.is_a?(String)

            plain!(x, depth + 1)
          end
        when Array then v.each { |x| plain!(x, depth + 1) }
        when String, Integer, true, false, nil then nil
        when Float then raise ValidationError, "a number that is not finite" unless v.finite?
        else raise ValidationError, "#{v.class} is not plain data (write times and dates as text)"
        end
      end

      # Other names for areas and zones ({"mill" => "mill2"}), wherever they
      # are named: "mill:yard" in any value or key, "area:mill", "zone:north",
      # the keys themselves. Ordinary text is left alone ("The mill: closed").
      def remap(doc, names)
        names = names.to_h { |a, b| [a.to_s, b.to_s] }.reject { |a, b| a == b }
        return doc if names.empty?

        names.each { |a, b| raise ValidationError, "#{b} is no proper name (small letters, digits, _)" unless ID.key?(b) && ID.key?(a) }
        raise ValidationError, "two things cannot have the same new name" if names.values.uniq.size != names.size

        pat = /(?<![a-z0-9_:])(#{names.keys.map { |k| Regexp.escape(k) }.join('|')})(?=:[a-z0-9_])|(?<=\barea:|\bzone:|\broom:|\bnpc:|\bitem:|\bexit:|\bvehicle:|\bmechanism:|\bvisit:|\btalk:|\bcollect:|\bdeliver:)(#{names.keys.map { |k| Regexp.escape(k) }.join('|')})(?![a-z0-9_])/
        swap = ->(s) { s.gsub(pat) { names[Regexp.last_match(0)] } }
        walk = lambda do |v|
          case v
          when Hash then v.to_h { |k, x| [swap.(k), walk.(x)] }
          when Array then v.map(&walk)
          when String then swap.(v)
          else v
          end
        end
        c = walk.(doc["content"])
        Array(c["areas"]).each { |a| rename(a, %w[key parent], names) }
        Array(c["zones"]).each { |z| rename(z, %w[key parent], names) }
        Array(c["parts"]).each { |p| rename(p, %w[area], names) }
        doc.merge("content" => c, "renamed" => (doc["renamed"] || {}).merge(names)).except("checksum")
      end

      def rename(h, fields, names) = fields.each { |f| h[f] = names[h[f]] if names.key?(h[f]) }

      # How many of what: for lists and previews.
      def summary(content)
        areas = Array(content["areas"])
        parts = Array(content["parts"])
        recs = [content["records"], *areas.map { |a| a["records"] }, *parts.map { |p| p["records"] }, *Array(content["zones"]).map { |z| z["records"] }].compact
        types = recs.each_with_object(Hash.new(0)) { |r, h| r.each { |t, list| h[t] += list.size if list.is_a?(Hash) } }
        all = areas + parts
        { "areas" => areas.size, "parts" => parts.size, "zones" => Array(content["zones"]).size, "terrains" => (content["terrains"] || {}).size,
          "rooms" => all.sum { |a| Array(a["rooms"]).size }, "exits" => all.sum { |a| Array(a["rooms"]).sum { |r| Array(r["exits"]).size } },
          "npcs" => all.sum { |a| Array(a["prototypes"]).count { |p| p["kind"] == "npc" } }, "objects" => all.sum { |a| Array(a["prototypes"]).count { |p| p["kind"] != "npc" } },
          "records" => types.sort.to_h }
      end
    end
  end
end
