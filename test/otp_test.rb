require "fileutils"
require "json"
require "logger"
require "minitest/autorun"
require "tmpdir"

module NumberStation
  def self.set_log(log)
    @log = log
  end

  def self.log
    @log
  end
end

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "number_station/otp"
require "number_station/pad_io"
require "number_station/make_onetime_pad"
require "number_station/encrypt_message"
require "number_station/decrypt_message"
require "number_station/examine_pads"
require "number_station/phonetic_conversion"

NumberStation.set_log(Logger.new(IO::NULL))

class OtpTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("otp-test")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.directory?(@dir)
  end

  def test_page_length_is_message_bytes_plus_authenticator
    path = NumberStation.make_otp(@dir, 5, 1, "Agent")
    data = JSON.parse(File.read(path))

    assert_equal 8, data["message_capacity"]
    assert_equal 32, data["mac_bytes"]
    assert_equal (8 + 32) * 2, data["pads"]["0"]["key"].length
    assert_equal 0o600, File.stat(path).mode & 0o777
    assert_match(/\A\d+-[0-9a-f]{8}\z/, data["id"])
  end

  def test_round_trip_covers_utf8_beyond_latin1
    path = book(length: 32, pages: 2)
    copy = receiver_copy(path)
    message = "HELLO café 你 €"

    ciphertext = NumberStation.encrypt_message(message, path, "0", nil)
    assert_match(/\APAGE 0\nGROUPS \d+\n/, ciphertext)
    assert_includes ciphertext, "\nMAC\n"

    assert_equal message, NumberStation.decrypt_message(ciphertext, copy, "00", nil)
    assert_equal "", page(path, "0")["key"]
    assert_equal true, page(path, "0")["consumed"]
    assert_equal "", page(copy, "0")["key"]
    assert_equal 32, JSON.parse(File.read(path))["message_capacity"]
    assert_equal 32, NumberStation.examine_pad_file(path)[:max_message_length]
  end

  def test_too_long_message_does_not_burn_the_page
    path = book(length: 4, pages: 1)
    before = File.binread(path)

    error = assert_raises(ArgumentError) do
      NumberStation.encrypt_message("12345", path, "0", nil)
    end

    assert_match(/left unchanged/, error.message)
    assert_equal before, File.binread(path)
  end

  def test_message_length_is_measured_in_bytes
    path = book(length: 4, pages: 1)
    copy = receiver_copy(path)
    before = File.binread(path)

    # Two characters, six UTF-8 bytes, over a 4-byte page.
    assert_raises(ArgumentError) { NumberStation.encrypt_message("€€", path, "0", nil) }
    assert_equal before, File.binread(path)

    # Two characters, four UTF-8 bytes, exactly the page.
    ciphertext = NumberStation.encrypt_message("éé", path, "0", nil)
    assert_equal "éé", NumberStation.decrypt_message(ciphertext, copy, "0", nil)
  end

  def test_second_encrypt_and_encrypt_after_decrypt_are_refused
    path = book(length: 32, pages: 1)
    copy = receiver_copy(path)
    ciphertext = NumberStation.encrypt_message("HELLO", path, "0", nil)

    assert_raises(ArgumentError) { NumberStation.encrypt_message("AGAIN", path, "0", nil) }
    assert_raises(ArgumentError) { NumberStation.decrypt_message(ciphertext, path, "0", nil) }

    assert_equal "HELLO", NumberStation.decrypt_message(ciphertext, copy, "0", nil)
    error = assert_raises(ArgumentError) { NumberStation.encrypt_message("REPLY", copy, "0", nil) }
    assert_match(/destroyed|consumed/, error.message)
  end

  def test_bad_ciphertext_does_not_destroy_the_page
    path = book(length: 32, pages: 1)
    copy = receiver_copy(path)
    ciphertext = NumberStation.encrypt_message("HELLO", path, "0", nil)
    key_before = page(copy, "0")["key"]

    bad_cases = []
    flipped = ciphertext.lines
    flipped[2][0] = flipped[2][0] == "a" ? "b" : "a"
    bad_cases << flipped.join

    bad_cases << ciphertext.sub(/GROUPS (\d+)/) { "GROUPS #{Integer($1, 10) + 1}" }
    bad_cases << ciphertext.sub(/\APAGE 0/, "PAGE 1")
    bad_cases << ciphertext.sub(/[0-9a-f]\nMAC/, "z\nMAC")
    bad_cases << "not a message"
    bad_cases << ciphertext.sub(/MAC\n[0-9a-f]/, "MAC\nq")
    bad_cases << ciphertext.sub(/(MAC\n)([0-9a-f])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2) == "a" ? "b" : "a"}" }

    bad_cases.each do |bad|
      assert_raises(ArgumentError) { NumberStation.decrypt_message(bad, copy, "0", nil) }
      assert_equal key_before, page(copy, "0")["key"]
      assert_equal false, page(copy, "0")["consumed"]
    end
  end

  def test_invalid_utf8_is_rejected_before_the_page_changes
    path = book(length: 32, pages: 1)
    before = File.binread(path)
    assert_raises(ArgumentError) { NumberStation.encrypt_message("\xff".b, path, "0", nil) }
    assert_equal before, File.binread(path)
  end

  def test_find_next_compares_message_bytes_with_page_capacity
    short = NumberStation.make_otp(@dir, 4, 1, "A")
    long = NumberStation.make_otp(@dir, 16, 1, "B")

    found = NumberStation.find_next_available_pad(@dir, "€€".bytesize, true, nil)
    assert_equal long, found[:pad_path]

    NumberStation.encrypt_message("x", long, "0", nil)
    assert_equal false, page(short, "0")["consumed"]
    assert_raises(ArgumentError) do
      NumberStation.find_next_available_pad(@dir, 6, true, nil)
    end
  end

  def test_ciphertext_and_plaintext_files_are_private
    path = book(length: 32, pages: 1)
    copy = receiver_copy(path)
    Dir.chdir(@dir) do
      NumberStation.encrypt_message("secret", path, "0", "string_input")
      encrypted = Dir["*_encrypted.txt"]
      assert_equal 1, encrypted.size
      assert_equal 0o600, File.stat(encrypted.first).mode & 0o777

      NumberStation.decrypt_message(File.read(encrypted.first), copy, "0", encrypted.first)
      decrypted = Dir["*_decrypted.txt"]
      assert_equal 1, decrypted.size
      assert_equal 0o600, File.stat(decrypted.first).mode & 0o777
      assert_equal "secret", File.read(decrypted.first)
    end
  end

  def test_phonetic_output_speaks_the_page_and_the_authenticator
    path = book(length: 32, pages: 1)
    Dir.chdir(@dir) do
      NumberStation.encrypt_message("HELLO", path, "0", "string_input")
      phonetic = NumberStation.to_phonetic(Dir["*_encrypted.txt"].first)
      assert_includes phonetic, "page zero"
      assert_includes phonetic, "groups two"
      assert_includes phonetic, "\nmac\n"
    end
  end

  def test_failed_ciphertext_write_leaves_the_page
    path = book(length: 32, pages: 1)
    before = File.binread(path)
    blocker = File.join(@dir, "blocked")
    File.write(blocker, "x")

    assert_raises(SystemCallError) do
      NumberStation.encrypt_message("secret", path, "0", output_path: File.join(blocker, "out.txt"))
    end

    assert_equal before, File.binread(path)
    assert_equal false, page(path, "0")["consumed"]
  end

  def test_failed_plaintext_write_leaves_the_page
    path = book(length: 32, pages: 1)
    copy = receiver_copy(path)
    ciphertext = NumberStation.encrypt_message("secret", path, "0", nil)
    before = File.binread(copy)
    blocker = File.join(@dir, "blocked-plain")
    File.write(blocker, "x")

    assert_raises(SystemCallError) do
      NumberStation.decrypt_message(ciphertext, copy, "0", output_path: File.join(blocker, "out.txt"))
    end

    assert_equal before, File.binread(copy)
    assert_equal false, page(copy, "0")["consumed"]
  end

  def test_invalid_utf8_after_a_matching_mac_leaves_the_page
    path = book(length: 32, pages: 1)
    enc_key, mac_key = NumberStation.split_key(page(path, "0")["key"])
    cipher = NumberStation.xor_bytes("\xff".b, enc_key)
    armored = NumberStation.format_armored(0, cipher, NumberStation.authenticator(mac_key, cipher))
    before = File.binread(path)

    error = assert_raises(ArgumentError) do
      NumberStation.decrypt_message(armored, path, "0", nil)
    end

    assert_match(/left unchanged/, error.message)
    assert_equal before, File.binread(path)
  end

  def book(length:, pages:)
    NumberStation.make_otp(@dir, length, pages, "Agent")
  end

  def receiver_copy(path)
    copy = "#{path}.receiver"
    FileUtils.cp(path, copy)
    copy
  end

  def page(path, number)
    JSON.parse(File.read(path))["pads"][number]
  end
end
