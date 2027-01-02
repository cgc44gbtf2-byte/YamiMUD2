# frozen_string_literal: true

module YamiMUD
  # One client socket, plain or TLS. Reads and writes are non-blocking; input
  # is decoded through the Telnet parser and assembled into lines, output is
  # optionally MCCP2-compressed and buffered until the socket is writable.
  #
  # Protective limits (all per connection, so one bad client never affects
  # another): maximum line length, maximum queued lines, maximum output
  # buffer (slow or stalled readers are disconnected instead of exhausting
  # memory), and a TLS handshake deadline.
  class Connection
    READ_CHUNK = 16_384
    MAX_READS_PER_POLL = 2 # (then it is the next one's turn)
    INPUT_BURST = 8 # seconds' worth of max_rate that may come at once
    HANDSHAKE_TIMEOUT = 15
    attr_reader :id, :remote_host, :connected_at, :telnet, :close_reason, :dropped_lines, :listener
    attr_accessor :session, :last_input_at, :protocols, :ascii_only, :on_ready
    # Server's Activity index (nil until the server tracks this connection).
    attr_accessor :activity
    # When true, output is only sent by flush (the server flushes every
    # connection once per loop iteration) instead of on every write.
    attr_accessor :deferred_flush
    # Called with (:in, :out or :state, text) while staff trace this
    # connection (GmcpWatch); nil otherwise. Never what somebody wrote.
    attr_accessor :tap

    include Output

    def initialize(socket, id:, max_line: 1024, max_output: 524_288, max_queue: 64, max_rate: 0, ssl_context: nil,
                   listener: "telnet", websocket: nil, ws_state: nil, secure: false, remote_host: nil)
      @tcp = socket
      @id = id
      @listener = listener
      @max_line = max_line
      @max_output = max_output
      @max_queue = max_queue
      @max_rate = max_rate.to_i
      @allowance = @max_rate * INPUT_BURST
      @allowance_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @secure = secure
      @remote_host = remote_host || begin
        socket.remote_address.ip_address
      rescue StandardError
        "unknown"
      end
      @in_buf = String.new(encoding: Encoding::BINARY)
      # Output is queued uncompressed in @out_buf (positions count raw bytes,
      # so barriers and urgent notices can be placed exactly) and moved to
      # @wire, compressed if MCCP is active at that position, as it is
      # released. @mccp_switches records where compression starts/stops.
      @out_buf = String.new(encoding: Encoding::BINARY)
      @wire = String.new(encoding: Encoding::BINARY)
      @mccp = false
      @mccp_switches = []
      @lines = []
      @closed = false
      @skip_lf = false
      @overlong = false
      @dropped_lines = 0
      @ascii_only = false
      @zstream = nil
      @queued_total = 0
      @received = 0
      @lines_in = 0
      @full = 0         # times the client did not take what was sent
      @most_waiting = 0 # the most that waited for it
      @released_pos = 0
      @barriers = []
      @connected_at = @last_input_at = Time.now
      @telnet = Telnet.new { |bytes| raw_write(bytes) if telnet_mode? }
      if websocket
        @ws = WebSocket::Codec.new(websocket)
        @ws_options = websocket
        @ws.restore(mode: ws_state["mode"], subprotocol: ws_state["subprotocol"]) if ws_state
        @ws_deadline = Time.now + HANDSHAKE_TIMEOUT
      end
      if ssl_context
        @ssl = OpenSSL::SSL::SSLSocket.new(socket, ssl_context)
        @ssl.sync_close = true
        @handshaking = true
        @handshake_wants_write = false
        @handshake_deadline = Time.now + HANDSHAKE_TIMEOUT
      end
      @stream = @ssl || @tcp
    end

    def io = @tcp

    def websocket? = !@ws.nil?

    def ws_mode = @ws&.mode

    def ws_state = @ws&.to_h

    def ready? = @ws.nil? || @ws.open?

    # Telnet negotiation applies to raw Telnet and the telnet WS subprotocol.
    def telnet_mode? = @ws.nil? || @ws.mode == :telnet

    def fileno = @tcp.fileno

    # Encrypted: TLS handled here, or relayed by the TLS front process.
    def tls? = !@ssl.nil? || @secure

    # TLS state lives in this process (cannot survive a copyover).
    def in_process_tls? = !@ssl.nil?

    def relayed? = @secure

    def handshaking? = !!@handshaking

    def closed? = @closed

    # A proxy's connection that has not said yet for whom it is.
    def from_proxy? = !!(@ws && !@ws.open? && @ws_options.trusted_proxies.include?(@remote_host))

    # Somebody's account is known.
    def signed_in? = !!(@session && @session.account)

    # Its address as the limits count it.
    def address_key
      return @address_key[1] if @address_key && @address_key[0].equal?(@remote_host)

      (@address_key = [@remote_host, Security::Address.key(@remote_host)])[1]
    end

    def lines_pending? = !@lines.empty?

    def queued_lines = @lines.size

    def next_line = @lines.shift

    def compressing? = @mccp

    def buffered_input? = !@closed && !@handshaking && !!@ssl && @ssl.pending.positive?

    def wants_write?
      return @handshake_wants_write if @handshaking

      !@wire.empty? || sendable_bytes.positive?
    end

    def handshake_expired?
      (@handshaking && Time.now > @handshake_deadline) || (@ws && !@ws.open? && !@closed && Time.now > @ws_deadline)
    end

    def read_available
      return continue_handshake if @handshaking

      MAX_READS_PER_POLL.times do
        chunk = @stream.read_nonblock(READ_CHUNK, exception: false)
        case chunk
        when :wait_readable, :wait_writable then return
        when nil
          close("remote closed")
          return
        else
          @received += chunk.bytesize
          return flooded if @max_rate.positive? && over_rate?(chunk.bytesize)

          @ws ? ws_ingest(chunk) : ingest(chunk)
          return if @closed
        end
      end
    rescue IOError, SystemCallError, OpenSSL::SSL::SSLError => e
      close("read error: #{e.class.name}")
    end

    def ingest(chunk)
      @last_input_at = Time.now
      data = telnet_mode? ? @telnet.feed(chunk) : chunk.b
      data.each_byte do |b|
        case b
        when 13
          finish_line
          @skip_lf = true
        when 10
          @skip_lf ? @skip_lf = false : finish_line
        when 0 then nil
        when 8, 127
          @skip_lf = false
          @in_buf.chop!
        else
          @skip_lf = false
          if @in_buf.bytesize < @max_line
            @in_buf << b
          else
            @overlong = true
          end
        end
      end
    end

    # Queue text (UTF-8, with \n line breaks) for the client.
    def write(text)
      return if @closed

      str = text.to_s
      unless str.encoding == Encoding::UTF_8 && str.valid_encoding?
        str = str.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
      str = str.encode(Encoding::US_ASCII, undef: :replace, invalid: :replace, replace: "?") if @ascii_only
      if str.include?("\n")
        str = str.include?("\r") ? str.gsub(/\r?\n/, "\r\n") : str.gsub("\n", "\r\n")
      end
      raw_write(telnet_mode? ? Telnet.escape(str) : str)
    end

    def raw_write(bytes)
      return if @closed

      bytes = bytes.b
      bytes = WebSocket.frame(@ws.mode == :plain ? WebSocket::TEXT : WebSocket::BINARY, bytes) if @ws&.open?
      transmit(bytes)
    end

    # A TEXT frame (GMCP in the gmcp.mudstandards.org subprotocol).
    def ws_text(payload)
      transmit(WebSocket.frame(WebSocket::TEXT, payload.to_s.encode(Encoding::UTF_8).b)) if @ws&.open?
    end

    def close(reason = "closed")
      return if @closed

      @activity&.closing!(self)
      if @ws&.open?
        frame = WebSocket.close_frame(1001, "server closing")
        @out_buf << frame
        @queued_total += frame.bytesize
      end
      begin
        unless @handshaking
          release_to_wire(@out_buf.bytesize)
          apply_mccp_switch(:off)
          @stream.write_nonblock(@wire, exception: false) unless @wire.empty?
        end
      rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
        nil
      end
      @closed = true
      @tap&.call(:state, "closed: #{reason}")
      @activity&.closed!(self)
      @close_reason = reason
      @out_buf.clear
      @wire.clear
      begin
        @zstream&.close
      rescue Zlib::Error
        nil
      end
      @zstream = nil
      begin
        @ssl&.stop unless @handshaking
      rescue StandardError
        nil
      end
      # Ends the connection itself, not only this process's copy of
      # it: whatever a child process still holds, the player is disconnected.
      begin
        @tcp.shutdown(Socket::SHUT_RDWR)
      rescue IOError, SystemCallError
        nil # (already gone)
      end
      begin
        @tcp.close
      rescue IOError, SystemCallError
        nil
      end
    end

    # Closes once what is queued has gone out: a page larger than
    # one write (the web client over TLS: more than one 16 KB record) was
    # cut short by closing straight after it. A client that stops reading
    # is still dropped at the handshake deadline (#handshake_expired?).
    def close_after_flush(reason)
      return if @closed

      flush
      return if @closed

      if @wire.empty? && sendable_bytes.zero?
        close(reason)
      else
        @close_after_flush = reason
        @activity&.output!(self)
      end
    end

    # Numbers for staff (Diagnostics::Network).
    def numbers
      { "received" => @received, "lines" => @lines_in, "queued_lines" => @lines.size, "max_queue" => @max_queue, "dropped_lines" => @dropped_lines,
        "sent" => @queued_total - @out_buf.bytesize - @wire.bytesize, "waiting" => @out_buf.bytesize + @wire.bytesize, "held" => held_bytes, "max_output" => @max_output,
        "most_waiting" => @most_waiting, "times_full" => @full, "max_rate" => @max_rate, "allowance" => @max_rate.positive? ? @allowance.round : nil,
        "compressed" => @mccp, "faults" => @telnet.faults.dup }.compact
    end

    # Prepares the socket to survive exec() for a copyover.
    def detach_for_exec!
      @tcp.close_on_exec = false
      @tcp.fileno
    end

    private

    # Everything that comes in costs time, a byte that is thrown away later
    # as well. Nobody types, pastes or asks for this much: a client that
    # sends more than its share would take it from everybody else.
    def over_rate?(bytes)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @allowance = [@allowance + ((now - @allowance_at) * @max_rate), @max_rate * INPUT_BURST].min - bytes
      @allowance_at = now
      @allowance.negative?
    end

    def flooded
      write("\n[You are sending too much at once. Disconnecting.]\n") unless @ws && !@ws.open?
      close("input flood")
    end

    def ws_ingest(chunk)
      @last_input_at = Time.now
      @ws.feed(chunk).each do |event, a, b|
        case event
        when :write then transmit(a)
        when :page then @ws_options.on_page&.call(@remote_host)
        when :close then close_after_flush("websocket closed")
        when :open
          if @ws.forwarded_for && @ws_options.trusted_proxies.include?(@remote_host)
            @remote_host = Security::Address.behind_proxy(@ws.forwarded_for, @ws_options.trusted_proxies) || @remote_host
          end
          @on_ready&.call(self)
        when :message
          if a == WebSocket::TEXT && @ws.mode == :gmcp
            @protocols&.gmcp_text(b)
          else
            data = b
            data += "\n".b unless @ws.mode == :telnet || data.end_with?("\n")
            ingest(data)
          end
        end
        break if @closed
      end
    end

    def continue_handshake
      result = @ssl.accept_nonblock(exception: false)
      case result
      when :wait_readable then @handshake_wants_write = false
      when :wait_writable then @handshake_wants_write = true
      else
        @handshaking = false
        flush
      end
    rescue OpenSSL::SSL::SSLError, IOError, SystemCallError => e
      close("TLS handshake failed: #{e.message[0, 80]}")
    end

    def finish_line
      line = @in_buf.dup.force_encoding(Encoding::UTF_8)
      line = line.scrub("?") unless line.valid_encoding?
      @in_buf.clear
      if @overlong
        @overlong = false
        write("[Input line too long; it was truncated.]\n")
      end
      if @lines.size >= @max_queue
        @dropped_lines += 1
        @tap&.call(:state, "a line was left out: #{@max_queue} wait already")
        write("[Input flood: line discarded.]\n") if @dropped_lines == 1 || (@dropped_lines % 50).zero?
      else
        @lines << line
        @lines_in += 1
        @tap&.call(:in, "a line of #{line.size} character#{'s' unless line.size == 1}")
        @activity&.input!(self)
      end
    end
  end
end
