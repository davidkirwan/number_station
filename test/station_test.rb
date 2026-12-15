require "fileutils"
require "json"
require "minitest/autorun"
require "rack/mock"
require "stringio"
require "tmpdir"

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "number_station/mcp/server"

class StationTest < Minitest::Test
  def setup
    @home = Dir.mktmpdir("station")
    @outside = nil
    @previous_home = ENV["NUMBER_STATION_HOME"]
    ENV["NUMBER_STATION_HOME"] = @home
    File.write(File.join(@home, "conf.yaml"), <<~YAML)
      logging:
        level: 4
      agent_list: []
    YAML
  end

  def teardown
    if @previous_home
      ENV["NUMBER_STATION_HOME"] = @previous_home
    else
      ENV.delete("NUMBER_STATION_HOME")
    end
    FileUtils.remove_entry(@home) if @home && File.directory?(@home)
    FileUtils.remove_entry(@outside) if @outside && File.directory?(@outside)
  end

  def test_issue_encrypt_and_decrypt_keep_keys_out_of_results
    created = NumberStation::Station.create_agent("Lark", location: "Berlin", handler_codeword: "NIGHTFALL")
    refute created.key?("handler_codeword")
    listed = JSON.generate(NumberStation::Station.list_agents)
    refute_includes listed, "NIGHTFALL"
    refute_includes listed, "handler_codeword"
    assert_includes listed, "Berlin"

    issued = NumberStation::Station.issue_book(agent: "Lark", pages: 2, length: 32)
    sender = issued["sender_book"]
    agent_book = issued["agent_book"]
    assert_equal File.binread(sender), File.binread(agent_book)
    assert_equal 0o600, File.stat(agent_book).mode & 0o777
    assert agent_book.end_with?(".agent.json")
    key = page_key(agent_book, "0")
    spare = page_key(agent_book, "1")
    refute_includes JSON.generate(issued), key
    assert_equal false, page(sender, "0")["consumed"]
    assert_equal false, page(agent_book, "0")["consumed"]

    stats = NumberStation::Station.pad_stats
    stats_json = JSON.generate(stats)
    refute_includes stats_json, key
    sender_row = stats.find { |row| row["role"] == "sender" }
    agent_row = stats.find { |row| row["role"] == "agent" }
    assert_equal File.basename(sender), sender_row["filename"]
    assert_equal File.basename(agent_book), agent_row["filename"]
    assert_equal ["0", "1"], sender_row["unused_pages"]
    assert_equal [], sender_row["consumed_pages"]

    encrypted = NumberStation::Station.encrypt(book: sender, page: "0", message: "hello station")
    refute_includes JSON.generate(encrypted), key
    assert_includes encrypted["ciphertext"], "PAGE 0\n"
    assert_equal true, page(sender, "0")["consumed"]
    assert_equal "", page(sender, "0")["key"]
    assert_equal false, page(agent_book, "0")["consumed"]
    assert_equal key, page_key(agent_book, "0")
    assert_equal 0o600, File.stat(encrypted["ciphertext_path"]).mode & 0o777

    decrypted = NumberStation::Station.decrypt(
      book: agent_book,
      page: "0",
      ciphertext_file: encrypted["ciphertext_path"]
    )
    assert_equal "hello station", decrypted["plaintext"]
    assert_equal "hello station", File.read(decrypted["plaintext_path"])
    assert_equal true, page(agent_book, "0")["consumed"]
    refute_includes JSON.generate(decrypted), spare
  end

  def test_export_result_is_a_path
    NumberStation::Station.create_agent("Lark")
    issued = NumberStation::Station.issue_book(agent: "Lark", pages: 2, length: 32)
    key = page_key(issued["agent_book"], "0")
    before = File.binread(issued["agent_book"])

    exported = NumberStation::Station.export_book(book: issued["agent_book"], format: "asciidoc")

    assert File.file?(exported["path"])
    assert exported["path"].end_with?(".asciidoc")
    refute_includes JSON.generate(exported), key
    assert_equal before, File.binread(issued["agent_book"])
    assert_equal before, File.binread(issued["sender_book"])
  end

  def test_paths_outside_the_station_are_rejected
    error = assert_raises(ArgumentError) do
      NumberStation::Station.encrypt(book: "/etc/passwd", page: "0", message: "hi")
    end
    assert_match(/outside the station/, error.message)

    assert_raises(ArgumentError) { NumberStation::Station.create_agent("../Lark") }
    assert_raises(ArgumentError) { NumberStation::Station.issue_book(agent: "Lark/../../tmp") }

    @outside = Dir.mktmpdir("outside-book")
    outside_book = File.join(@outside, "book.json")
    File.write(outside_book, "{}")
    File.symlink(outside_book, File.join(@home, "linked.json"))
    assert_raises(ArgumentError) do
      NumberStation::Station.encrypt(book: File.join(@home, "linked.json"), page: "0", message: "hi")
    end
  end

  def test_tools_omit_handler_and_page_keys
    created = NumberStation::MCPServer::CreateAgent.call(
      name: "Lark",
      handler_codeword: "NIGHTFALL",
      server_context: nil
    )
    refute created.error?
    refute_includes created.content.first[:text], "NIGHTFALL"

    issued = NumberStation::Station.issue_book(agent: "Lark", pages: 2, length: 32)
    key = page_key(issued["sender_book"], "1")
    server = NumberStation::MCPServer.build
    parsed = call_tool(server, "encrypt", {
      "book" => issued["sender_book"],
      "page" => "0",
      "message" => "by wire"
    })
    text = parsed.dig("result", "content", 0, "text")

    refute parsed["error"]
    refute parsed.dig("result", "isError")
    assert_includes text, "PAGE 0"
    refute_includes text, key

    refused = NumberStation::MCPServer::EncryptMessage.call(
      book: "/etc/passwd",
      page: "0",
      message: "hi",
      server_context: nil
    )
    assert refused.error?
    refute_includes refused.content.first[:text], key

    listed = server.handle_json(JSON.generate(jsonrpc: "2.0", id: 1, method: "tools/list"))
    assert_includes listed, "station_clock"
    assert_includes listed, "list_agents"
    assert_includes listed, "pad_stats"
    assert_includes listed, "issue_book"
    assert_includes listed, "encrypt_for_agent"
    assert_includes listed, "decrypt_from_agent"
    assert_includes listed, "export_book"
  end

  def test_http_bind_and_mcp_path
    defaults = NumberStation::MCPServer.parse_options([])
    assert_equal false, defaults[:stdio]
    assert_nil defaults[:host]
    assert_nil defaults[:port]
    assert_equal({ stdio: true, http: false, host: nil, port: nil }, NumberStation::MCPServer.parse_options(["--stdio"]))
    assert_raises(ArgumentError) { NumberStation::MCPServer.parse_options(["--stdio", "--port", "8080"]) }

    unbound = NumberStation::MCPServer.http_bind
    assert_equal "127.0.0.1", unbound[:host]
    assert_equal 8080, unbound[:port]

    File.write(File.join(@home, "conf.yaml"), <<~YAML)
      logging:
        level: 4
      server:
        host: station.local
        port: 9091
      agent_list: []
    YAML
    bound = NumberStation::MCPServer.http_bind
    assert_equal "station.local", bound[:host]
    assert_equal 9091, bound[:port]
    overridden = NumberStation::MCPServer.http_bind(host: "127.0.0.1", port: 9092)
    assert_equal "127.0.0.1", overridden[:host]
    assert_equal 9092, overridden[:port]

    File.write(File.join(@home, "conf.yaml"), "server:\n  port: nope\n")
    assert_raises(ArgumentError) { NumberStation::MCPServer.http_bind }
    assert_raises(ArgumentError) { NumberStation::MCPServer.http_bind(host: "../x") }
    assert_raises(ArgumentError) { NumberStation::MCPServer.http_bind(port: 0) }

    File.write(File.join(@home, "conf.yaml"), <<~YAML)
      logging:
        level: 4
      server:
        host: "0.0.0.0"
        port: 9091
      agent_list: []
    YAML
    endpoint = NumberStation::MCPServer.build_http
    mock = Rack::MockRequest.new(endpoint.app)
    payload = JSON.generate(
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: {
        protocolVersion: "2025-11-25",
        capabilities: {},
        clientInfo: { name: "station-test", version: "0" }
      }
    )
    headers = {
      "HTTP_ACCEPT" => "application/json, text/event-stream",
      "CONTENT_TYPE" => "application/json",
      input: payload
    }
    refused = mock.post("/mcp", headers.merge("HTTP_HOST" => "evil.example:9091"))
    assert_equal 403, refused.status

    missing = mock.post("/nope", headers.merge("HTTP_HOST" => "127.0.0.1:9091"))
    assert_equal 404, missing.status

    opened = mock.post("/mcp", headers.merge("HTTP_HOST" => "127.0.0.1:9091"))
    assert_equal 200, opened.status
    assert opened.headers["mcp-session-id"]
    body = JSON.parse(opened.body)
    assert_equal "number_station", body.dig("result", "serverInfo", "name")
    assert_equal "2025-11-25", body.dig("result", "protocolVersion")
  ensure
    endpoint.transport.close if endpoint
  end

  def test_activation_stores_a_renewal_date_and_the_clock_is_local
    created = NumberStation::Station.create_agent("Lark", location: "Tokyo", handler_codeword: "NIGHTFALL")
    refute created.key?("handler_codeword")

    active = NumberStation::Station.activate_agent("Lark", start_date: "2026-12-15", end_date: "2027-12-15")
    assert_equal true, active["active"]
    assert_equal "2026-12-15", active["start_date"]
    assert_equal "2027-12-15", active["end_date"]

    cleared = NumberStation::Station.activate_agent("Lark", start_date: "2026-12-15")
    assert_nil cleared["end_date"]
    assert_equal true, cleared["active"]

    error = assert_raises(ArgumentError) do
      NumberStation::Station.activate_agent("Lark", start_date: "2026-12-15", end_date: "2026-12-14")
    end
    assert_includes error.message, "on or after"
    listed = JSON.generate(NumberStation::Station.list_agents)
    refute_includes listed, "handler_codeword"
    refute_includes listed, "NIGHTFALL"

    clock = NumberStation::Station.station_clock
    assert_equal Date.today.to_s, clock["today"]
    assert_kind_of Integer, clock["utc_offset_seconds"]
    refute_nil clock["timezone"]

    renewed = NumberStation::MCPServer::ActivateAgent.call(
      name: "Lark",
      start_date: "2026-12-15",
      end_date: "2027-12-15",
      server_context: nil
    )
    refute renewed.error?
    assert_includes renewed.content.first[:text], "2027-12-15"
    refute_includes renewed.content.first[:text], "handler_codeword"
  end

  def test_direction_tools_use_the_sender_book
    NumberStation::Station.create_agent("Lark")
    issued = NumberStation::Station.issue_book(agent: "Lark", pages: 2, length: 32)
    sender = issued["sender_book"]
    agent_book = issued["agent_book"]
    found = NumberStation.find_next_available_pad(nil, nil, true, "Lark")
    assert_equal sender, found[:pad_path]
    refute_match(/\.agent\.json\z/, found[:pad_path])

    outbound = NumberStation::Station.encrypt_for_agent(agent: "Lark", message: "for the field")
    refute_includes JSON.generate(outbound), page_key(agent_book, "1")
    assert_equal true, page(sender, "0")["consumed"]
    assert_equal false, page(agent_book, "0")["consumed"]
    assert_equal true, outbound["agent_page_unused"]
    assert_equal agent_book, outbound["agent_book"]

    refused = assert_raises(ArgumentError) do
      NumberStation::Station.decrypt_from_agent(agent: "Lark", ciphertext: outbound["ciphertext"])
    end
    assert_includes refused.message, sender
    assert_includes refused.message, agent_book
    assert_includes refused.message, "was not used"
    assert_equal false, page(agent_book, "0")["consumed"]
    assert_equal true, page(sender, "0")["consumed"]

    low_level = assert_raises(ArgumentError) do
      NumberStation::Station.encrypt(book: sender, page: "0", message: "again")
    end
    assert_includes low_level.message, "does not use the agent copy"
    assert_equal false, page(agent_book, "0")["consumed"]

    parsed = call_tool(NumberStation::MCPServer.build, "decrypt_from_agent", {
      "agent" => "Lark",
      "ciphertext" => outbound["ciphertext"]
    })
    assert parsed.dig("result", "isError")
    assert_includes parsed.dig("result", "content", 0, "text"), "was not used"
    assert_equal false, page(agent_book, "0")["consumed"]
  end

  def test_inbound_armor_matches_the_sender_copy_that_still_has_the_page
    NumberStation::Station.create_agent("Lark")
    first = NumberStation::Station.issue_book(agent: "Lark", pages: 2, length: 32)
    second = NumberStation::Station.issue_book(agent: "Lark", pages: 2, length: 32)
    assert second["sender_book"] < first["sender_book"]

    fresh_key = page_key(second["sender_book"], "0")
    armor = NumberStation::Station.encrypt(book: first["agent_book"], page: "0", message: "matched book")
    assert_equal false, page(first["sender_book"], "0")["consumed"]
    opened = NumberStation::Station.decrypt_from_agent(agent: "Lark", ciphertext: armor["ciphertext"])
    assert_equal "matched book", opened["plaintext"]
    assert_equal first["sender_book"], opened["book"]
    assert_equal first["agent_book"], opened["agent_book"]
    assert_equal fresh_key, page_key(second["sender_book"], "0")
    assert_equal false, page(second["sender_book"], "0")["consumed"]
    assert_equal true, page(first["sender_book"], "0")["consumed"]
  end

  def test_decrypt_from_agent_uses_the_sender_book_when_that_page_is_unused
    NumberStation::Station.create_agent("Lark")
    issued = NumberStation::Station.issue_book(agent: "Lark", pages: 2, length: 32)
    armor = NumberStation::Station.encrypt(book: issued["agent_book"], page: "0", message: "from the field")
    assert_equal true, page(issued["agent_book"], "0")["consumed"]
    assert_equal false, page(issued["sender_book"], "0")["consumed"]

    opened = NumberStation::Station.decrypt_from_agent(agent: "Lark", ciphertext: armor["ciphertext"])
    assert_equal "from the field", opened["plaintext"]
    assert_equal issued["sender_book"], opened["book"]
    assert_equal true, page(issued["sender_book"], "0")["consumed"]
    refute_includes JSON.generate(opened), page_key(issued["sender_book"], "1")
  end

  def call_tool(server, name, arguments)
    raw = server.handle_json(JSON.generate(
      jsonrpc: "2.0",
      id: 2,
      method: "tools/call",
      params: { name: name, arguments: arguments }
    ))
    JSON.parse(raw)
  end

  def page(path, number)
    JSON.parse(File.read(path))["pads"][number]
  end

  def page_key(path, number)
    key = page(path, number)["key"]
    refute_nil key
    assert key.length > 32
    key
  end
end
