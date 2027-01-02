# frozen_string_literal: true

module YamiMUD
  module Exchange
    # Files of content and what was taken in (engine.exchange): the `content`
    # command and the Studio's Content exchange page. Files are in
    # <data>/exchange; what was imported is remembered there too, so that it
    # can be undone.
    class System
      LOG = "exchange/imports.json"
      NAME = /\A[a-z0-9][a-z0-9_\-]{0,59}\z/
      KEEP = 50
      PLANS = 5
      FILES = 200 # that builders may fill; administrators go on

      def initialize(engine)
        @engine = engine
        @plans = {}
        @seq = 0
      end

      def dir = File.join(@engine.config.path_for("storage.data_dir"), "exchange")

      def export(selectors, **options) = Exporter.new(@engine).export(selectors, **options)

      def files
        Dir.children(dir).grep(/\.(json|ya?ml)\z/).reject { |f| f == "imports.json" }.sort.map do |f|
          st = File.stat(File.join(dir, f))
          { "name" => f, "bytes" => st.size, "at" => st.mtime.to_i }
        end
      rescue SystemCallError
        []
      end

      # Writes it where the server keeps its files. Returns the file's name.
      # over: may it take the place of a file that is there?
      def write(doc, name, format = "json", over: true)
        ext = format.to_s.start_with?("y") ? "yaml" : "json"
        name = name.to_s.downcase.sub(/\.(json|ya?ml)\z/, "")
        raise ValidationError, "a file's name is small letters, digits, _ and - (up to 60)" unless NAME.match?(name) && name != "imports"
        unless over
          raise ValidationError, "there is a file #{name}.#{ext} already; give another name (content export ... as <name>)" if File.exist?(File.join(dir, "#{name}.#{ext}"))
          raise ValidationError, "there are #{FILES} files already; an administrator has to clear some away (exchange/ in the data directory)" if files.size >= FILES
        end

        FileUtils.mkdir_p(dir)
        AtomicFile.write(File.join(dir, "#{name}.#{ext}"), Bundle.dump(doc, ext), fsync: false, keep_previous: false)
        "#{name}.#{ext}"
      end

      # Only files of that folder, by their plain names.
      def read(name)
        name = name.to_s.downcase
        found = files.map { |f| f["name"] }.find { |f| f == name || f.sub(/\.\w+\z/, "") == name } or raise ValidationError, "there is no file #{name} ('content files')"
        path = File.join(dir, found)
        raise ValidationError, "the file is too large" if File.size(path) > MAX_BYTES
        raise ValidationError, "that is not a plain file" if File.symlink?(path) || !File.file?(path)

        Bundle.parse(File.read(path, encoding: "UTF-8"))
      end

      # A plan, made in slices; done.call(number, plan, error). It is kept for a
      # while under its number, to be carried out as it was looked at.
      def plan(doc, names: {}, on_conflict: "stop", by: nil, &done)
        @engine.jobs.start("content import", work: -> { Importer.new(@engine).plan(doc, names: names, on_conflict: on_conflict, by: by) }, done: lambda do |plan, err|
          next done.call(nil, nil, err) if err

          done.call(keep(plan), plan, nil)
        end)
      end

      def keep(plan)
        @plans[@seq += 1] = plan
        @plans.shift if @plans.size > PLANS
        @seq
      end

      def planned(number) = @plans[number.to_i] || raise(ValidationError, "there is no plan #{number}; look at the file again")

      def import!(number, by:)
        plan = planned(number)
        before = Importer.new(@engine).apply!(plan, by: by)
        @plans.delete(number.to_i)
        list = log
        id = (list.last&.dig("id") || 0) + 1
        list << { "id" => id, "at" => Time.now.to_i, "by" => by.to_s, "name" => plan.doc["name"], "before" => before, "summary" => Bundle.summary(plan.doc["content"]).reject { |_, v| v == 0 || v == {} } }
        list.shift while list.size > KEEP
        save(list)
        Log.audit("CONTENT IMPORT #{id} by #{by}: #{plan.doc['name']} (#{plan.areas.keys.join(', ')}#{' and the geography' if plan.geo})")
        @engine.events.publish(:content_imported, id: id, name: plan.doc["name"], by: by, areas: plan.areas.keys)
        id
      end

      def log
        doc = @engine.world.pending_document(LOG)
        doc = nil if doc == :deleted
        doc ||= @engine.store.read_json(LOG) || {}
        Array(doc["imports"])
      end

      def save(list) = @engine.world.queue_write(LOG, { "format" => 1, "imports" => list })

      # Takes an import back: areas as they were before it, new ones gone.
      def undo!(id, by:)
        list = log
        e = list.find { |x| x["id"] == id.to_i } or raise ValidationError, "there is no import #{id} ('content imports')"
        raise ValidationError, "import #{id} was taken back already" if e["undone"]

        later = list.select { |x| x["id"] > e["id"] && !x["undone"] && !(x["before"]["areas"].keys & e["before"]["areas"].keys).empty? }
        raise ValidationError, "import #{later.last['id']} changed the same areas later: take that back first" unless later.empty?

        Importer.new(@engine).undo!(e["before"], by: by)
        e["undone"] = Time.now.to_i
        save(list)
        Log.audit("CONTENT IMPORT #{id} taken back by #{by}")
        true
      end

      def tidy(_sweep) = nil
    end
  end
end
