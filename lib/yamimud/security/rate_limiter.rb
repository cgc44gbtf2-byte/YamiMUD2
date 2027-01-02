# frozen_string_literal: true

module YamiMUD
  module Security
    # In-memory abuse limits that survive reconnecting:
    #
    # * new connections per IP per minute (an IPv6 address counts as its
    #   network: Address.key);
    # * failed logins per IP in a sliding window (then the IP is blocked);
    # * consecutive failed logins per account (then the account is locked
    #   with exponential back-off). Locks are temporary so an attacker cannot
    #   permanently lock a victim out, and messages never reveal which limit
    #   applied or whether an account exists.
    #
    # What is remembered about an address or a name ends by itself (#prune!):
    # a name is counted whether or not there is such an account, and somebody
    # trying names must not fill the memory with them.
    class RateLimiter
      # Failures of a name are forgotten this long after the last one (always
      # later than its longest lock), and never more names than this are kept:
      # those with the fewest failures, and the oldest, go first.
      ACCOUNT_MEMORY = 86_400
      ACCOUNTS_MAX = 20_000

      def initialize(clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, connections_per_minute: 30,
                     ip_failures: 10, ip_window: 600, ip_block: 900, account_failures: 5,
                     account_lock_base: 30, account_lock_max: 3600)
        @clock = clock
        @conn_limit = connections_per_minute
        @ip_failures = ip_failures
        @ip_window = ip_window
        @ip_block = ip_block
        @account_failures = account_failures
        @lock_base = account_lock_base
        @lock_max = account_lock_max
        @connections = Hash.new { |h, k| h[k] = [] }
        @ip_fail = Hash.new { |h, k| h[k] = [] }
        @ip_blocked_until = {}
        @acct_fail = Hash.new(0)
        @acct_last = {} # when it last failed
        @acct_locked_until = {}
      end

      def self.from_config(config)
        new(connections_per_minute: config["security.connections_per_minute"],
            ip_failures: config["security.ip_failure_limit"], account_failures: config["security.account_failure_limit"])
      end

      def allow_connection?(ip)
        ip = Address.key(ip)
        now = @clock.call
        list = @connections[ip]
        list.shift while list.first && list.first < now - 60
        return false if list.size >= @conn_limit

        list << now
        true
      end

      # A connection that only fetched a page of the web client is not one to
      # play with, and does not count against the limit; up to PAGES times
      # as many of them a minute, after which they do.
      PAGES = 6

      def page_served(ip)
        ip = Address.key(ip)
        now = @clock.call
        list = (@pages ||= Hash.new { |h, k| h[k] = [] })[ip]
        list.shift while list.first && list.first < now - 60
        return if list.size >= @conn_limit * PAGES

        list << now
        @connections[ip].pop if @connections.key?(ip)
      end

      # Seconds until a login attempt is allowed, or nil if allowed now.
      def login_blocked(ip:, account:)
        ip = Address.key(ip)
        now = @clock.call
        waits = []
        waits << (@ip_blocked_until[ip] - now) if @ip_blocked_until[ip] && @ip_blocked_until[ip] > now
        key = name_key(account)
        waits << (@acct_locked_until[key] - now) if @acct_locked_until[key] && @acct_locked_until[key] > now
        waits.empty? ? nil : waits.max.ceil
      end

      def login_failed(ip:, account:)
        ip = Address.key(ip)
        now = @clock.call
        list = @ip_fail[ip]
        list.shift while list.first && list.first < now - @ip_window
        list << now
        if list.size >= @ip_failures
          @ip_blocked_until[ip] = now + @ip_block
          Log.warn("login: blocking #{ip} for #{@ip_block}s after #{list.size} failures")
        end
        key = name_key(account)
        n = (@acct_fail[key] += 1)
        @acct_last[key] = now
        trim_accounts! if @acct_fail.size > ACCOUNTS_MAX
        return unless n >= @account_failures

        lock = [@lock_base * (2**(n - @account_failures)), @lock_max].min
        @acct_locked_until[key] = now + lock
        Log.warn("login: account #{key} locked for #{lock}s after #{n} consecutive failures")
      end

      def login_succeeded(ip:, account:)
        key = name_key(account)
        [@acct_fail, @acct_last, @acct_locked_until].each { |h| h.delete(key) }
        @ip_fail.delete(Address.key(ip))
      end

      # Serialisable state (relative times, so it survives a restart).
      def to_h
        now = @clock.call
        {
          "ip_blocked" => @ip_blocked_until.transform_values { |t| (t - now).round(1) }.select { |_, v| v.positive? },
          "account_locked" => @acct_locked_until.transform_values { |t| (t - now).round(1) }.select { |_, v| v.positive? },
          "account_failures" => @acct_fail.dup,
          "account_failed_ago" => @acct_last.transform_values { |t| (now - t).round(1) },
          "ip_failures" => @ip_fail.transform_values { |l| l.map { |t| (now - t).round(1) } }.reject { |_, v| v.empty? }
        }
      end

      # `elapsed`: wall-clock seconds since the state was saved.
      def restore(h, elapsed: 0)
        now = @clock.call
        (h["ip_blocked"] || {}).each { |k, v| @ip_blocked_until[k] = now + v - elapsed if v - elapsed > 0 }
        (h["account_locked"] || {}).each { |k, v| @acct_locked_until[k] = now + v - elapsed if v - elapsed > 0 }
        ago = h["account_failed_ago"] || {} # (not in a file of before 1.1.8: as if it had just failed)
        (h["account_failures"] || {}).each do |k, v|
          @acct_fail[k] = v.to_i
          @acct_last[k] = now - ago[k].to_f - elapsed
        end
        (h["ip_failures"] || {}).each do |k, ages|
          kept = ages.map { |a| a + elapsed }.select { |a| a < @ip_window }
          @ip_fail[k] = kept.map { |a| now - a }.sort unless kept.empty?
        end
        self
      end

      # Drops stale entries (called periodically).
      def prune!
        now = @clock.call
        @connections.delete_if { |_, l| l.empty? || l.last < now - 60 }
        @pages&.delete_if { |_, l| l.empty? || l.last < now - 60 }
        @ip_fail.delete_if { |_, l| l.empty? || l.last < now - @ip_window }
        @ip_blocked_until.delete_if { |_, t| t < now }
        @acct_locked_until.delete_if { |_, t| t < now }
        long_ago = now - [ACCOUNT_MEMORY, @lock_max * 2].max
        @acct_last.select { |_, t| t < long_ago }.each_key { |k| forget_account(k) unless @acct_locked_until.key?(k) }
      end

      # How much is remembered (for the metrics and the tests).
      def sizes
        { "addresses" => [@connections, @pages, @ip_fail, @ip_blocked_until].compact.flat_map(&:keys).uniq.size, "accounts" => @acct_fail.size }
      end

      private

      # (whatever was sent as a name: no longer than names are)
      def name_key(account) = account.to_s.downcase[0, 40]

      def forget_account(key) = [@acct_fail, @acct_last].each { |h| h.delete(key) }

      # Too many names at once: a tenth of them goes. Locked ones stay.
      def trim_accounts!
        free = @acct_fail.keys.reject { |k| @acct_locked_until.key?(k) }
        free.sort_by { |k| [@acct_fail[k], @acct_last[k].to_f] }.first(ACCOUNTS_MAX / 10).each { |k| forget_account(k) }
      end
    end
  end
end
