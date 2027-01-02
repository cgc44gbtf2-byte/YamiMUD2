# frozen_string_literal: true

module YamiMUD
  # Incremental Telnet protocol parser and option negotiator (RFC 854/855,
  # with RFC 1143-style pending state so negotiations can never loop).
  #
  # `feed(bytes)` strips protocol data and returns plain application bytes.
  # Raw replies go out through the block given to the constructor. A
  # `delegate` (Protocols::Client) is told when options change state and
  # receives every subnegotiation:
  #
  #   delegate.telnet_option(side, option, enabled)  # side: :local | :remote
  #   delegate.telnet_subneg(option, data)
  #
  # "local" options are ones this server performs (WILL/WONT), "remote" ones
  # the client performs (DO/DONT).
  class Telnet
    IAC = 255
    DONT = 254
    DO = 253
    WONT = 252
    WILL = 251
    SB = 250
    GA = 249
    AYT = 246
    NOP = 241
    SE = 240
    EOR_CMD = 239

    ECHO = 1
    SGA = 3
    TTYPE = 24
    EOR = 25
    NAWS = 31
    NEW_ENVIRON = 39
    CHARSET = 42
    MSDP = 69
    MSSP = 70
    MCCP2 = 86
    MXP = 91
    GMCP = 201

    NAMES = {
      ECHO => "ECHO", SGA => "SGA", TTYPE => "TTYPE", EOR => "EOR", NAWS => "NAWS",
      NEW_ENVIRON => "NEW-ENVIRON", CHARSET => "CHARSET", MSDP => "MSDP", MSSP => "MSSP",
      MCCP2 => "MCCP2", MXP => "MXP", GMCP => "GMCP"
    }.freeze

    DEFAULT_REMOTE = [NAWS, TTYPE, NEW_ENVIRON].freeze
    DEFAULT_LOCAL = [SGA, EOR, CHARSET, MSDP, MSSP, MCCP2, MXP, GMCP].freeze
    MAX_SUBNEG = 32_768

    attr_accessor :delegate
    # Called with (:in or :out, text) for each negotiation while staff trace
    # this connection (GmcpWatch); nil otherwise.
    attr_accessor :tap
    # What the client did that is not Telnet as it should be: {"what" => how often}.
    def faults = (@faults ||= Hash.new(0))

    def self.escape(bytes)
      b = bytes.b
      b.include?("\xFF".b) ? b.gsub("\xFF".b, "\xFF\xFF".b) : b
    end

    def initialize(accept_local: DEFAULT_LOCAL, accept_remote: DEFAULT_REMOTE, &sender)
      @sender = sender
      @accept_local = accept_local
      @accept_remote = accept_remote
      @state = :data
      @verb = nil
      @sb = String.new(encoding: Encoding::BINARY)
      @local = {}
      @remote = {}
      @pending_local = {}
      @queued_local = {}
      @pending_remote = {}
      @delegate = nil
    end

    def feed(bytes)
      out = String.new(encoding: Encoding::BINARY)
      bytes.each_byte do |b|
        case @state
        when :data
          b == IAC ? @state = :iac : out << b
        when :iac then command(b, out)
        when :opt
          negotiate(@verb, b)
          @state = :data
        when :sb
          if b == IAC
            @state = :sb_iac
          elsif @sb.bytesize < MAX_SUBNEG
            @sb << b
          elsif !@sb_long
            @sb_long = true
            faults["a subnegotiation that is too long"] += 1
          end
        when :sb_iac
          if b == SE
            @state = :data
            dispatch_subneg(@sb)
          elsif b == IAC
            @sb << IAC if @sb.bytesize < MAX_SUBNEG
            @state = :sb
          else
            @state = :data
            faults["a subnegotiation without an end"] += 1
          end
        end
      end
      out
    end

    # -- initiating negotiation -------------------------------------------

    # An offer made while a withdrawal of the same option still
    # waits for the client's DONT (echo turned back on, then off again for
    # a retried password) is queued and sent once that DONT arrives: before,
    # it was dropped and the retry was echoed in plain sight.
    def offer(opt)
      return if @local[opt]
      return @queued_local[opt] = true if @pending_local[opt] == false
      return if @pending_local.key?(opt)

      @pending_local[opt] = true
      send_cmd(WILL, opt)
    end

    def withdraw(opt)
      @queued_local.delete(opt)
      return unless @local[opt]

      @local[opt] = false
      @pending_local[opt] = false
      send_cmd(WONT, opt)
      notify(:local, opt, false)
    end

    def request(opt)
      return if @remote[opt] || @pending_remote.key?(opt)

      @pending_remote[opt] = true
      send_cmd(DO, opt)
    end
    alias request_remote request

    # Server-side echo hides the client's typing (passwords).
    def echo_off! = offer(ECHO)
    def echo_on! = withdraw(ECHO)

    def local_enabled?(opt) = !!@local[opt]
    def remote_enabled?(opt) = !!@remote[opt]

    # Forget a local option without negotiating (used after copyover for
    # MCCP, whose stream was terminated before the restart).
    def reset_local(opt)
      @local.delete(opt)
      @pending_local.delete(opt)
      @queued_local.delete(opt)
    end

    def send_subneg(opt, payload = "")
      @tap&.call(:out, "SB #{name_of(opt)} (#{payload.to_s.bytesize} bytes)") unless opt == GMCP # (GMCP has a watch of its own)
      @sender.call([IAC, SB, opt].pack("C*") + Telnet.escape(payload.to_s) + [IAC, SE].pack("C*"))
    end

    def send_command(cmd) = @sender.call([IAC, cmd].pack("C*"))

    def state = { "local" => stringify(@local), "remote" => stringify(@remote) }

    def restore(h)
      @local = (h["local"] || {}).to_h { |k, v| [k.to_i, v] }
      @remote = (h["remote"] || {}).to_h { |k, v| [k.to_i, v] }
    end

    def describe
      on = ->(t) { t.select { |_, v| v }.keys.map { |o| NAMES[o] || o.to_s }.sort }
      { local: on.(@local), remote: on.(@remote) }
    end

    # An option by its name, for people.
    def name_of(opt) = NAMES[opt] || "option #{opt}"

    private

    VERBS = { WILL => "WILL", WONT => "WONT", DO => "DO", DONT => "DONT" }.freeze

    def stringify(h) = h.to_h { |k, v| [k.to_s, v] }

    def command(b, out)
      @state = :data
      case b
      when IAC then out << IAC
      when WILL, WONT, DO, DONT
        @verb = b
        @state = :opt
      when SB
        @sb = String.new(encoding: Encoding::BINARY)
        @sb_long = false
        @state = :sb
      when AYT then @sender.call("\r\n[yes]\r\n".b)
      end
    end

    def negotiate(verb, opt)
      @tap&.call(:in, "#{VERBS[verb]} #{name_of(opt)}")
      case verb
      when WILL
        if @pending_remote.key?(opt)
          @pending_remote.delete(opt)
          @remote[opt] = true
          notify(:remote, opt, true)
        elsif @remote[opt]
          nil
        elsif @accept_remote.include?(opt)
          @remote[opt] = true
          send_cmd(DO, opt)
          notify(:remote, opt, true)
        else
          send_cmd(DONT, opt)
        end
      when WONT
        if @pending_remote.key?(opt)
          @pending_remote.delete(opt)
          @remote[opt] = false
        elsif @remote[opt]
          @remote[opt] = false
          send_cmd(DONT, opt)
          notify(:remote, opt, false)
        end
      when DO
        if @pending_local.key?(opt)
          wanted = @pending_local.delete(opt)
          if wanted
            @local[opt] = true
            notify(:local, opt, true)
          end
        elsif @local[opt]
          nil
        elsif @accept_local.include?(opt)
          @local[opt] = true
          send_cmd(WILL, opt)
          notify(:local, opt, true)
        else
          send_cmd(WONT, opt)
        end
      when DONT
        if @pending_local.key?(opt)
          @pending_local.delete(opt)
          @local[opt] = false
          offer(opt) if @queued_local.delete(opt)
        elsif @local[opt]
          @local[opt] = false
          send_cmd(WONT, opt)
          notify(:local, opt, false)
        end
      end
    end

    def notify(side, opt, enabled)
      @delegate&.telnet_option(side, opt, enabled)
    end

    def dispatch_subneg(data)
      return if data.empty?

      @tap&.call(:in, "SB #{name_of(data.getbyte(0))} (#{data.bytesize - 1} bytes)") unless data.getbyte(0) == GMCP
      @delegate&.telnet_subneg(data.getbyte(0), data.byteslice(1..) || "".b)
    end

    def send_cmd(verb, opt)
      @tap&.call(:out, "#{VERBS[verb]} #{name_of(opt)}")
      @sender.call([IAC, verb, opt].pack("C*"))
    end
  end
end
