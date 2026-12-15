=begin
 Ruby Number Station
 Author: David Kirwan https://gitub.com/davidkirwan
 Licence: GPL 3.0
 NumberStation is a collection of utilities to aid in the running of a number station
    Copyright (C) 2018  David Kirwan

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program.  If not, see <https://www.gnu.org/licenses/>.
=end

require "json"
require "optparse"
require "yaml"
require "mcp"
require "number_station/station"

module NumberStation
  # MCP server for one station directory. The default listens for Streamable
  # HTTP. --stdio keeps the JSON-RPC stream on standard input and output.
  # Tool results are paths, page numbers, counts, and message text. Page keys
  # and handler codewords are left in the station files.
  module MCPServer
    module Responses
      def finish(data)
        MCP::Tool::Response.new(
          [{ type: "text", text: JSON.generate(data) }],
          structured_content: data
        )
      end

      def failure(error)
        text = if error.is_a?(JSON::ParserError)
          "Pad file is not valid JSON."
        else
          error.message.to_s
        end
        MCP::Tool::Response.new([{ type: "text", text: text }], error: true)
      end

      def perform
        finish(yield)
      rescue StandardError => error
        failure(error)
      end
    end

    class StationTool < MCP::Tool
      extend Responses

      def self.mark(read_only:, destructive:, idempotent:)
        annotations(
          read_only_hint: read_only,
          destructive_hint: destructive,
          idempotent_hint: idempotent,
          open_world_hint: false
        )
      end

      def self.object_schema(properties, required)
        input_schema(
          properties: properties,
          required: required,
          additionalProperties: false
        )
      end
    end

    class StationClock < StationTool
      tool_name "station_clock"
      description "Report the process date, timezone, and UTC offset. Book filenames and a default start date use this date."
      object_schema({}, [])
      mark(read_only: true, destructive: false, idempotent: true)

      def self.call(server_context: nil)
        perform { Station.station_clock }
      end
    end

    class ListAgents < StationTool
      tool_name "list_agents"
      description "List agents in the station config. Handler codewords are omitted."
      object_schema({}, [])
      mark(read_only: true, destructive: false, idempotent: true)

      def self.call(server_context: nil)
        perform { Station.list_agents }
      end
    end

    class PadStats < StationTool
      tool_name "pad_stats"
      description "List every sender book and .agent.json delivery copy. Each row has a role, counts, and page numbers. Page keys are omitted."
      object_schema({}, [])
      mark(read_only: true, destructive: false, idempotent: true)

      def self.call(server_context: nil)
        perform { Station.pad_stats }
      end
    end

    class CreateAgent < StationTool
      tool_name "create_agent"
      description "Create an inactive agent. A handler codeword is stored and is not returned."
      object_schema(
        {
          name: { type: "string", description: "Agent name. A letter, then letters, digits, underscores, or hyphens." },
          location: { type: "string" },
          handler_codeword: { type: "string", description: "Stored on the agent. Omitted from results." }
        },
        ["name"]
      )
      mark(read_only: false, destructive: false, idempotent: false)

      def self.call(name:, location: nil, handler_codeword: nil, server_context: nil)
        perform { Station.create_agent(name, location: location, handler_codeword: handler_codeword) }
      end
    end

    class ActivateAgent < StationTool
      tool_name "activate_agent"
      description "Mark an agent active and set the start date. Today is the default. An omitted end date is cleared. A provided end date is the renewal date, and the agent stays active."
      object_schema(
        {
          name: { type: "string" },
          start_date: { type: "string", description: "YYYY-MM-DD. Today when omitted." },
          end_date: { type: "string", description: "YYYY-MM-DD renewal date. Omit it to clear the end date." }
        },
        ["name"]
      )
      mark(read_only: false, destructive: false, idempotent: false)

      def self.call(name:, start_date: nil, end_date: nil, server_context: nil)
        perform { Station.activate_agent(name, start_date: start_date, end_date: end_date) }
      end
    end

    class IssueBook < StationTool
      tool_name "issue_book"
      description "Write a sender book that stays at the station and an .agent.json copy for delivery to the agent. No page is used. The result names both files and omits page keys."
      object_schema(
        {
          agent: { type: "string" },
          pages: { type: "integer", description: "Number of pages. Defaults to 500." },
          length: { type: "integer", description: "Message capacity in bytes. Defaults to 500 and is rounded up to a multiple of 4." }
        },
        ["agent"]
      )
      mark(read_only: false, destructive: true, idempotent: false)

      def self.call(agent:, pages: nil, length: nil, server_context: nil)
        perform do
          options = { agent: agent }
          options[:pages] = pages unless pages.nil?
          options[:length] = length unless length.nil?
          Station.issue_book(**options)
        end
      end
    end

    class EncryptMessage < StationTool
      tool_name "encrypt"
      description "Encrypt one message with one page of a sender book. That page is destroyed in that book only. The result includes the ciphertext, the agent copy path, and whether the agent's page is still unused."
      object_schema(
        {
          book: { type: "string", description: "Path of the sender book, inside the station directory." },
          page: { type: ["string", "integer"], description: "Page number. It must match an unused page." },
          message: { type: "string" },
          message_file: { type: "string", description: "UTF-8 file inside the station. Omit when message is set." }
        },
        ["book", "page"]
      )
      mark(read_only: false, destructive: true, idempotent: false)

      def self.call(book:, page:, message: nil, message_file: nil, server_context: nil)
        perform { Station.encrypt(book: book, page: page, message: message, message_file: message_file) }
      end
    end

    class DecryptMessage < StationTool
      tool_name "decrypt"
      description "Decrypt one message with one page of a sender book. Use this for traffic from the agent. A matching authenticator destroys that page in the named book. Returns the plaintext and its path."
      object_schema(
        {
          book: { type: "string", description: "Path of the sender book, inside the station directory." },
          page: { type: ["string", "integer"], description: "Page number from the ciphertext PAGE line." },
          ciphertext: { type: "string" },
          ciphertext_file: { type: "string", description: "Armored file inside the station. Omit when ciphertext is set." }
        },
        ["book", "page"]
      )
      mark(read_only: false, destructive: true, idempotent: false)

      def self.call(book:, page:, ciphertext: nil, ciphertext_file: nil, server_context: nil)
        perform do
          Station.decrypt(book: book, page: page, ciphertext: ciphertext, ciphertext_file: ciphertext_file)
        end
      end
    end

    class ExportBook < StationTool
      tool_name "export_book"
      description "Write a book as AsciiDoc, LaTeX, or PDF beside the book. The written file contains page keys. The result is only the path and format."
      object_schema(
        {
          book: { type: "string" },
          format: { type: "string", enum: ["asciidoc", "latex", "pdf"] }
        },
        ["book", "format"]
      )
      mark(read_only: false, destructive: true, idempotent: true)

      def self.call(book:, format:, server_context: nil)
        perform { Station.export_book(book: book, format: format) }
      end
    end

    class EncryptForAgent < StationTool
      tool_name "encrypt_for_agent"
      description "Encrypt a message to an agent. Chooses the oldest sender book and its first unused page. The agent copy is left unused."
      object_schema(
        {
          agent: { type: "string" },
          message: { type: "string" },
          message_file: { type: "string", description: "UTF-8 file inside the station. Omit when message is set." }
        },
        ["agent"]
      )
      mark(read_only: false, destructive: true, idempotent: false)

      def self.call(agent:, message: nil, message_file: nil, server_context: nil)
        perform { Station.encrypt_for_agent(agent: agent, message: message, message_file: message_file) }
      end
    end

    class DecryptFromAgent < StationTool
      tool_name "decrypt_from_agent"
      description "Decrypt armor received from an agent. Reads the PAGE line and tries unused pages on that agent's sender books only. The agent copy is not used."
      object_schema(
        {
          agent: { type: "string" },
          ciphertext: { type: "string" },
          ciphertext_file: { type: "string", description: "Armored file inside the station. Omit when ciphertext is set." }
        },
        ["agent"]
      )
      mark(read_only: false, destructive: true, idempotent: false)

      def self.call(agent:, ciphertext: nil, ciphertext_file: nil, server_context: nil)
        perform { Station.decrypt_from_agent(agent: agent, ciphertext: ciphertext, ciphertext_file: ciphertext_file) }
      end
    end

    TOOLS = [
      StationClock,
      ListAgents,
      PadStats,
      CreateAgent,
      ActivateAgent,
      IssueBook,
      EncryptMessage,
      DecryptMessage,
      EncryptForAgent,
      DecryptFromAgent,
      ExportBook
    ].freeze

    def self.build
      MCP::Server.new(
        name: "number_station",
        version: NumberStation::VERSION,
        instructions: "The sender book stays at the station. Encrypt outbound traffic with it and decrypt inbound traffic with it. The .agent.json file is delivered to the agent, and using it at the station spends the agent's page. An end_date on an active agent is the renewal date. Deactivation is not a tool. station_clock reports the process date used for book filenames. Results omit page keys and handler codewords. issue_book, encrypt, decrypt, encrypt_for_agent, decrypt_from_agent, and export_book write or destroy key material.",
        tools: TOOLS
      )
    end

    def self.start
      MCP::Server::Transports::StdioTransport.new(build).open
    end

    # Streamable HTTP on /mcp. Host and port come from the arguments, then
    # conf.yaml server.host and server.port, then 127.0.0.1:8080.
    # Sessions live in this process, so the listener is one Puma process.
    def self.serve(host: nil, port: nil)
      endpoint = build_http(host: host, port: port)
      announce_listener(endpoint)
      require "puma"
      require "puma/launcher"
      launcher = Puma::Launcher.new(
        puma_configuration(endpoint),
        log_writer: Puma::LogWriter.new($stderr, $stderr)
      )
      begin
        launcher.run
      ensure
        endpoint.transport.close
      end
    end

    def self.parse_options(argv)
      options = { stdio: false, http: false, host: nil, port: nil }
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: number_station-mcp [--stdio] [--host HOST] [--port PORT]"
        opts.on("--stdio", "Speak MCP on standard input and standard output") do
          options[:stdio] = true
        end
        opts.on("--http", "Listen for Streamable HTTP on /mcp") do
          options[:http] = true
        end
        opts.on("--host HOST", "Listen address. Overrides conf.yaml server.host") do |value|
          options[:host] = value
        end
        opts.on("--port PORT", Integer, "Listen port. Overrides conf.yaml server.port") do |value|
          options[:port] = value
        end
      end
      parser.parse!(argv)
      if options[:stdio] && (options[:http] || !options[:host].nil? || !options[:port].nil?)
        raise ArgumentError, "Pass either --stdio or the listen options."
      end
      options
    end

    def self.http_bind(host: nil, port: nil)
      configured = configured_server
      bind_host = host.nil? ? configured[:host] : host
      bind_port = port.nil? ? configured[:port] : port
      bind_host = DEFAULT_HTTP_HOST if bind_host.nil?
      bind_port = DEFAULT_HTTP_PORT if bind_port.nil?
      {
        host: validate_bind_host(bind_host),
        port: validate_bind_port(bind_port)
      }
    end

    def self.build_http(host: nil, port: nil)
      require "rack"
      require "rack/urlmap"
      bind = http_bind(host: host, port: port)
      extras = wildcard_bind?(bind[:host]) ? [] : [bind[:host]]
      transport = MCP::Server::Transports::StreamableHTTPTransport.new(
        build,
        allowed_hosts: extras
      )
      app = Rack::URLMap.new("/mcp" => transport)
      HttpEndpoint.new(app: app, transport: transport, host: bind[:host], port: bind[:port])
    end

    DEFAULT_HTTP_HOST = "127.0.0.1"
    DEFAULT_HTTP_PORT = 8080
    WILDCARD_BIND_HOSTS = ["0.0.0.0", "::", "*"].freeze
    BIND_HOST = /
      \A
      (?:
        [A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?
        (?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*
        |
        (?:\d{1,3}\.){3}\d{1,3}
        |
        [0-9A-Fa-f:]*:[0-9A-Fa-f:]*
      )
      \z
    /x
    private_constant :WILDCARD_BIND_HOSTS, :BIND_HOST

    class HttpEndpoint
      attr_reader :app, :transport, :host, :port

      def initialize(app:, transport:, host:, port:)
        @app = app
        @transport = transport
        @host = host
        @port = port
      end
    end

    def self.configured_server
      path = File.join(NumberStation.station_home, "conf.yaml")
      return {} unless File.file?(path)

      data = YAML.safe_load(File.read(path), permitted_classes: [Date, Time], aliases: true)
      server = data.is_a?(Hash) ? data["server"] : nil
      return {} unless server.is_a?(Hash)

      host = server["host"]
      port = server["port"]
      {
        host: host.nil? || host.to_s.strip.empty? ? nil : host.to_s.strip,
        port: port.nil? ? nil : validate_bind_port(port)
      }
    rescue ArgumentError
      raise
    rescue StandardError => error
      raise ArgumentError, "Station config could not be read: #{error.message}"
    end
    private_class_method :configured_server

    def self.validate_bind_host(host)
      value = host.to_s.strip
      unless BIND_HOST.match?(value)
        raise ArgumentError, "Host must be a hostname or an IP address."
      end
      value
    end
    private_class_method :validate_bind_host

    def self.validate_bind_port(port)
      value = case port
      when Integer
        port
      when String
        raise ArgumentError, "Port must be an integer." unless port.match?(/\A[1-9]\d*\z/)
        Integer(port, 10)
      else
        raise ArgumentError, "Port must be an integer."
      end
      unless (1..65_535).cover?(value)
        raise ArgumentError, "Port must be between 1 and 65535."
      end
      value
    end
    private_class_method :validate_bind_port

    def self.wildcard_bind?(host)
      WILDCARD_BIND_HOSTS.include?(host.to_s.downcase)
    end
    private_class_method :wildcard_bind?

    def self.announce_listener(endpoint)
      if wildcard_bind?(endpoint.host)
        $stderr.puts "number_station-mcp listening on #{endpoint.host}:#{endpoint.port}, path /mcp"
        $stderr.puts "Clients on this machine use http://127.0.0.1:#{endpoint.port}/mcp"
        $stderr.puts "The listener accepts unauthenticated calls, including ones that destroy pad pages. Publish it to 127.0.0.1 only."
      else
        $stderr.puts "number_station-mcp listening on http://#{endpoint.host}:#{endpoint.port}/mcp"
      end
    end
    private_class_method :announce_listener

    def self.puma_configuration(endpoint)
      bind = puma_bind(endpoint.host, endpoint.port)
      app = endpoint.app
      Puma::Configuration.new do |user|
        user.bind bind
        user.app app
        user.workers 0
        user.threads 1, 4
      end
    end
    private_class_method :puma_configuration

    def self.puma_bind(host, port)
      formatted = host.include?(":") ? "[#{host}]" : host
      "tcp://#{formatted}:#{port}"
    end
    private_class_method :puma_bind
  end
end
