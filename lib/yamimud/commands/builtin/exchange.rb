# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # `content`: world content as files (docs/EXCHANGE.md).
      module ExchangeCommand
        module_function

        def register(r)
          r.register("content", capability: "build", category: "building", abbrev: false,
                                usage: "content [export <what> [and <what>] [as <name>] [yaml] | files | preview <file> [<old>=<new>] [skip | replace] | import <number> | imports | undo <number>]",
                                help: "World content as a file, to keep or to take into another game. 'content export area:mill as mill' writes one on the server. " \
                                      "'content preview mill' shows what it would change and checks it; 'content import' then does it. Files hold no accounts, characters or possessions.") do |ctx|
            run(ctx)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
        end

        def run(ctx)
          x = ctx.engine.exchange
          case ctx.arg(0).to_s.downcase
          when "" then ctx.reply(help_text)
          when "export" then export(ctx, x)
          when "files"
            ctx.require!("admin")
            f = x.files
            ctx.reply(f.empty? ? "There are no files yet." : Views.table(f.map { |h| [h["name"], "#{(h['bytes'] / 1024.0).round(1)} KB", Time.at(h["at"]).strftime("%Y-%m-%d %H:%M")] }, %w[file size written], viewer: ctx.actor))
          when "preview" then preview(ctx, x)
          when "import"
            ctx.require!("admin")
            n = ctx.arg(1) || ctx.fail!("content import <number>, the number that 'content preview' gave")
            id = x.import!(n.delete_prefix("#"), by: ctx.actor.name)
            ctx.reply("{green}Done.{x} This was import #{id}. 'content undo #{id}' takes it back.")
          when "imports"
            ctx.require!("admin")
            l = x.log.last(20).reverse
            ctx.reply(l.empty? ? "Nothing was imported yet." : Views.table(l.map { |e| [e["id"], e["name"], e["by"], Time.at(e["at"]).strftime("%Y-%m-%d %H:%M"), e["undone"] ? "taken back" : ""] }, %w[number content by when state], viewer: ctx.actor))
          when "undo"
            ctx.require!("admin")
            x.undo!(ctx.arg(1) || ctx.fail!("content undo <number> ('content imports')"), by: ctx.actor.name)
            ctx.reply("Import #{ctx.arg(1)} was taken back.")
          else ctx.usage!
          end
        end

        def help_text
          <<~TEXT.chomp
            {bwhite}World content as files{x}
              content export <what> [and <what>] [as <name>] [yaml]
                what: area:mill, room:mill:yard, npc:mill:miller, item:mill:sack, zone:north, zone:north+areas, quest:old_well,
                trigger:mill:bell, records:faction, pack:combat, world
              content files                          the files on the server
              content preview <file> [mill=mill2]    what it would change, checked; nothing is changed yet
                add 'skip' to leave alone what is here already and different, or 'replace' to overwrite it
              content import <number>                does it, all at once
              content imports, content undo <number> what was imported, and taking it back
          TEXT
        end

        def export(ctx, x)
          words = ctx.rest(1)
          yaml = words.sub!(/\s+(?:as\s+)?ya?ml\z/i, "") ? "yaml" : "json"
          words.sub!(/\s+as\s+([a-z0-9_\-]+)\z/i, "")
          name = Regexp.last_match && Regexp.last_match(1)
          list = words.split(/\s+and\s+|[\s,]+/i).reject(&:empty?)
          ctx.fail!("What? For example: content export area:mill") if list.empty?
          allowed!(ctx, list)
          actor = ctx.actor
          over = ctx.can?("admin")
          ctx.engine.jobs.start("content export", work: -> { x.export(list, name: name) }, done: lambda do |doc, err|
            next actor.send_text("{red}#{ANSI.escape(err.message)}{x}") if err

            file = x.write(doc, name || list.first.tr(":+", "__"), yaml, over: over)
            actor.send_text("Written to #{file}: #{counts(Exchange::Bundle.summary(doc['content']))}." \
                            "#{"\nIt needs the packs #{doc['requires']['packs'].join(', ')}." unless doc['requires']['packs'].empty?}" \
                            "#{"\n#{doc['left_out'].size} thing(s) are not in it because they are code ('left_out' in the file lists them)." if doc['left_out']}")
          rescue ValidationError => e
            actor.send_text("{red}#{ANSI.escape(e.message)}{x}")
          end)
          ctx.reply("Exporting...")
        end

        def allowed!(ctx, list)
          return if ctx.can?("admin")

          list.each do |s|
            key = Exchange::Exporter.area_of(s.downcase)
            a = key && ctx.world.areas[key]
            ctx.fail!("You may export areas that you build, and what is in them; #{s} takes an administrator.") unless a && ctx.world.can_build?(ctx.account, a)
          end
        end

        def counts(s)
          h = s.reject { |k, v| k == "records" || v.zero? }.map { |k, v| "#{v} #{v == 1 ? k.sub(/s\z/, '') : k}" }
          (h + s["records"].map { |t, n| "#{n} #{t.tr('_', ' ')}" }).join(", ")
        end

        def preview(ctx, x)
          ctx.require!("admin")
          file = ctx.arg(1) or ctx.fail!("content preview <file> ('content files' lists them)")
          names = {}
          how = "stop"
          ctx.rest(2).split.each do |w|
            case w
            when /\A([a-z0-9_]+)=([a-z0-9_]+)\z/i then names[Regexp.last_match(1).downcase] = Regexp.last_match(2).downcase
            when /\A(skip|replace)\z/i then how = w.downcase
            else ctx.fail!("#{w}? Give new names as old=new, and 'skip' or 'replace'.")
            end
          end
          actor = ctx.actor
          x.plan(x.read(file), names: names, on_conflict: how, by: actor.name) do |n, plan, err|
            next actor.send_text("{red}#{ANSI.escape(err.message)}{x}") if err

            actor.send_text(describe(n, plan))
          end
          ctx.reply("Looking at #{file}...")
        end

        def describe(n, plan)
          h = plan.to_h
          by = h["items"].group_by { |i| i["state"] }
          lines = ["{bwhite}#{ANSI.escape(h['name'].to_s)}{x}: #{counts(h['summary'])}"]
          lines << "  new: #{by['new'].first(20).map { |i| i['what'] }.join(', ')}#{" and #{by['new'].size - 20} more" if by['new'].size > 20}" if by["new"]
          lines << "  the same as here: #{by['same'].size}" if by["same"]
          (by["changed"] || []).first(15).each { |i| lines << "  {yellow}different{x} #{i['what']}: #{ANSI.escape(i['changes'].first(6).join('; '))}#{'...' if i['changes'].size > 6}" }
          h["errors"].first(20).each { |e| lines << "  {red}error{x} #{ANSI.escape(e)}" }
          h["warnings"].first(15).each { |w| lines << "  {yellow}warning{x} #{ANSI.escape(w)}" }
          lines << if !h["ok"] && h["errors"].empty? then "#{h['conflicts'].size} thing(s) are here already and different. Look again with 'skip' to leave them as they are, 'replace' to overwrite them, or a new name for the area (old=new)."
                   elsif !h["ok"] then "{red}This cannot be imported.{x}"
                   elsif !h["changes"] then "There is nothing new in it."
                   else "It is in order. 'content import #{n}' does it."
                   end
          lines.join("\n")
        end
      end
    end
  end
end
