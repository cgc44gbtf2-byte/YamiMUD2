# frozen_string_literal: true

module YamiMUD
  # Process-wide logging facade. Every exception swallowed by an isolation
  # boundary is logged here with a short incident id that is also shown to the
  # affected player, so reports can be matched to log entries.
  module Log
    FORMATTER = proc do |severity, time, _prog, msg|
      "#{time.utc.strftime('%Y-%m-%dT%H:%M:%S.%3NZ')} #{severity.ljust(5)} #{Log.one_entry(msg)}\n"
    end

    # A message may quote what somebody sent (a name that failed to sign
    # in). It must not be able to look like an entry of its own, to write
    # codes to the terminal of whoever reads the log, or to fill the disk:
    # its further lines are indented, other control characters are shown as
    # what they are, and it has an end.
    MAX_ENTRY = 32_768
    def self.one_entry(msg)
      t = msg.to_s
      t = t.dup.force_encoding(Encoding::UTF_8) if t.encoding == Encoding::BINARY
      t = t.scrub("?") unless t.valid_encoding?
      t = "#{t[0, MAX_ENTRY]} ... (#{t.size - MAX_ENTRY} more)" if t.size > MAX_ENTRY
      return t unless t.match?(/[\x00-\x08\x0A-\x1F\x7F]/)

      t.gsub(/\r?\n(?! {2})/, "\n    ").gsub(/[\x00-\x08\x0B-\x1F\x7F]/) { |c| format("\\x%02X", c.ord) }
    end

    LEVELS = %w[debug info warn error fatal].freeze

    # Fans log writes out to several IO targets.
    class MultiIO
      def initialize(*targets)
        @targets = targets
      end

      def write(*args)
        @targets.each do |t|
          t.write(*args)
        rescue IOError, SystemCallError
          nil
        end
      end

      def close
        @targets.each do |t|
          next if t == $stdout || t == $stderr

          t.close
        rescue IOError
          nil
        end
      end
    end

    # A log file that starts anew when it is full: yamimud.log becomes
    # yamimud.log.1, that one .2, and so on; the oldest goes. Another process
    # that has the same file open (the TLS front) goes on in the one it has.
    class TurningFile
      def initialize(path, max_bytes: 0, keep: 5)
        @path = path
        @max = max_bytes.to_i
        @keep = [keep.to_i, 1].max
        open!
      end

      def write(*args)
        @file.write(*args).tap do |n|
          @size += n
          turn! if @max.positive? && @size >= @max
        end
      end

      def close = @file.close

      private

      def open!
        @file = File.open(@path, File::WRONLY | File::APPEND | File::CREAT, 0o600)
        @file.sync = true
        @size = @file.size
      end

      # Nothing that goes wrong here may cost an entry: then the old file is
      # written on.
      def turn!
        (@keep - 1).downto(1) { |i| File.rename("#{@path}.#{i}", "#{@path}.#{i + 1}") if File.exist?("#{@path}.#{i}") }
        File.rename(@path, "#{@path}.1")
        old = @file
        open!
        old.close
      rescue SystemCallError, IOError
        @size = 0
      end
    end

    class << self
      attr_writer :logger

      def logger
        @logger ||= ::Logger.new($stdout).tap { |l| l.formatter = FORMATTER }
      end

      def setup(level: "info", file: nil, stdout: true, max_mb: 0, keep: 5)
        targets = []
        targets << $stdout if stdout
        if file
          FileUtils.mkdir_p(File.dirname(file))
          targets << TurningFile.new(file, max_bytes: max_mb.to_f * 1024 * 1024, keep: keep)
        end
        io = targets.empty? ? File.open(File::NULL, "w") : MultiIO.new(*targets)
        l = ::Logger.new(io)
        l.level = LEVELS.include?(level.to_s) ? level.to_s : "info"
        l.formatter = FORMATTER
        @logger = l
      end

      def null!
        @logger = ::Logger.new(File::NULL)
        @audit = nil
      end

      # Security-relevant actions (role changes, bans, kicks, bootstrap,
      # copyovers, reloads, shutdowns) go to a separate append-only file as
      # well as the main log.
      def setup_audit(file)
        FileUtils.mkdir_p(File.dirname(file), mode: 0o700)
        f = File.open(file, File::WRONLY | File::APPEND | File::CREAT, 0o600)
        f.sync = true
        @audit = ::Logger.new(f)
        @audit.formatter = FORMATTER
      end

      def audit(msg)
        logger.info("AUDIT #{msg}")
        @audit&.info(msg)
      end

      def debug(msg) = logger.debug(msg)
      def info(msg) = logger.info(msg)
      def warn(msg) = logger.warn(msg)
      def error(msg)
        @error_count = error_count + 1
        logger.error(msg)
      end

      def fatal(msg)
        @error_count = error_count + 1
        logger.fatal(msg)
      end

      # Errors and exceptions logged by this process (a deployment's health
      # check compares it with the count when the engine was created).
      def error_count = @error_count || 0

      # Logs an exception with backtrace and returns a short incident id.
      def exception(error, context = nil)
        incident = SecureRandom.hex(4)
        @error_count = error_count + 1
        trace = (error.backtrace || []).first(20).join("\n    ")
        prefix = context ? "#{context}: " : ""
        logger.error("[incident #{incident}] #{prefix}#{error.class}: #{error.message}\n    #{trace}")
        incident
      rescue StandardError
        incident
      end
    end
  end
end
