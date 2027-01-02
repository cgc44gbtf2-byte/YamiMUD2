# frozen_string_literal: true

require "ipaddr"

module YamiMUD
  module Security
    # Network addresses, as the limits count them.
    module Address
      module_function

      # The one that counts: an IPv4 address as it is, and of an IPv6 address
      # the network (its first 64 bits). One line has 2**64 addresses there and
      # could show a new one with every connection.
      def key(ip)
        s = ip.to_s
        return s unless s.include?(":")

        a = IPAddr.new(s.split("%", 2).first)
        a = a.native if a.ipv4_mapped?
        a.ipv4? ? a.to_s : "#{a.mask(64)}/64"
      rescue IPAddr::Error
        s
      end

      # Who is behind a proxy. Each proxy adds the address it was called from
      # at the end of X-Forwarded-For; what stands before that is only what
      # the caller said. So: from the end, the first that is not one of the
      # trusted proxies. nil if that is no address.
      def behind_proxy(header, trusted)
        list = header.to_s.split(",").map(&:strip).reject(&:empty?).last(16)
        ip = list.reverse.find { |a| !trusted.include?(a) } or return nil
        IPAddr.new(ip)
        ip
      rescue IPAddr::Error
        nil
      end
    end
  end
end
