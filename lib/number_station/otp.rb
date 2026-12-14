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

require "openssl"

module NumberStation
  # Bytes of each page reserved as a one-time HMAC-SHA256 key. The rest of the
  # page is the XOR pad. Both halves are destroyed together when the page is used.
  MAC_BYTES = 32
  HEX_GROUP = 8

  def self.normalize_pad_num(pad_num)
    text = pad_num.to_s
    unless text.match?(/\A\d+\z/)
      raise ArgumentError, "Pad number must be a non-negative integer"
    end
    Integer(text, 10).to_s
  end

  def self.plaintext_bytes(message)
    raise ArgumentError, "Message is not valid UTF-8" unless message.valid_encoding?
    message.encode(Encoding::UTF_8).dup.force_encoding(Encoding::BINARY)
  rescue EncodingError
    raise ArgumentError, "Message is not valid UTF-8"
  end

  def self.bytes_to_plaintext(bytes)
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    unless text.valid_encoding?
      raise ArgumentError, "Decrypted bytes are not valid UTF-8. The page key was destroyed because the authenticator matched."
    end
    text
  end

  def self.parse_hex(text, label = "data")
    cleaned = text.to_s.gsub(/[[:space:]]/, "")
    return "".dup.force_encoding(Encoding::BINARY) if cleaned.empty?
    unless cleaned.match?(/\A[0-9a-fA-F]+\z/)
      raise ArgumentError, "Non-hex digit in #{label}"
    end
    if cleaned.size.odd?
      raise ArgumentError, "#{label} hex length must be even"
    end
    [cleaned].pack("H*")
  end

  def self.bytes_to_hex(bytes)
    bytes.unpack("H*").first
  end

  def self.group_hex(hex, group_size = HEX_GROUP)
    cleaned = hex.to_s.gsub(/[[:space:]]/, "")
    return "" if cleaned.empty?
    cleaned.scan(/.{1,#{group_size}}/).join(" ")
  end

  def self.encryption_capacity(hex_key)
    hex = hex_key.to_s.gsub(/[[:space:]]/, "")
    return 0 if hex.empty?
    bytes = hex.length / 2
    bytes > MAC_BYTES ? bytes - MAC_BYTES : 0
  end

  def self.page_capacity(pad_data, page)
    actual = encryption_capacity(page["key"].to_s)
    stated = pad_data["message_capacity"]
    return actual if stated.nil?
    [stated.to_i, actual].min
  end

  def self.book_capacity(pad_data)
    stated = pad_data["message_capacity"]
    return stated.to_i unless stated.nil?
    pages = pad_data["pads"]
    return 0 unless pages.is_a?(Hash)
    pages.values.map { |page| encryption_capacity(page["key"].to_s) }.max || 0
  end

  def self.split_key(hex_key)
    raw = parse_hex(hex_key, "pad key")
    if raw.bytesize <= MAC_BYTES
      raise ArgumentError, "Pad key must be longer than the #{MAC_BYTES}-byte authenticator"
    end
    enc_len = raw.bytesize - MAC_BYTES
    [raw.byteslice(0, enc_len), raw.byteslice(enc_len, MAC_BYTES)]
  end

  def self.xor_bytes(message, pad)
    if message.bytesize > pad.bytesize
      raise ArgumentError, "Message is longer than the one-time pad page"
    end
    Array.new(message.bytesize) { |i| message.getbyte(i) ^ pad.getbyte(i) }.pack("C*")
  end

  def self.authenticator(mac_key, ciphertext)
    OpenSSL::HMAC.digest("SHA256", mac_key, ciphertext)
  end

  def self.fixed_length_equal?(left, right)
    return false unless left.bytesize == right.bytesize
    diff = 0
    left.bytesize.times { |i| diff |= left.getbyte(i) ^ right.getbyte(i) }
    diff == 0
  end

  def self.format_armored(pad_num, ciphertext, mac)
    ciphertext_groups = group_hex(bytes_to_hex(ciphertext)).split(" ")
    mac_groups = group_hex(bytes_to_hex(mac)).split(" ")
    lines = ["PAGE #{pad_num}", "GROUPS #{ciphertext_groups.size}"]
    ciphertext_groups.each_slice(8) { |slice| lines << slice.join(" ") }
    lines << "MAC"
    mac_groups.each_slice(8) { |slice| lines << slice.join(" ") }
    "#{lines.join("\n")}\n"
  end

  def self.parse_armored(text)
    lines = text.to_s.split(/\r?\n/).map(&:strip).reject(&:empty?)
    unless lines[0]&.match(/\APAGE (\d+)\z/)
      raise ArgumentError, "Encrypted message must start with a PAGE line"
    end
    page = normalize_pad_num($1)
    unless lines[1]&.match(/\AGROUPS (\d+)\z/)
      raise ArgumentError, "Encrypted message is missing a GROUPS line"
    end
    declared = Integer($1, 10)
    mac_at = lines.index("MAC")
    if mac_at.nil? || mac_at < 2
      raise ArgumentError, "Encrypted message is missing a MAC line"
    end
    ciphertext_groups = lines[2...mac_at].flat_map { |line| line.split(/\s+/) }
    mac_groups = lines[(mac_at + 1)..-1].to_a.flat_map { |line| line.split(/\s+/) }
    if ciphertext_groups.size != declared
      raise ArgumentError, "GROUPS says #{declared} but the ciphertext has #{ciphertext_groups.size} groups"
    end
    if mac_groups.empty?
      raise ArgumentError, "Encrypted message is missing a MAC value"
    end
    ciphertext_groups.each { |group| check_hex_group(group, "ciphertext") }
    mac_groups.each { |group| check_hex_group(group, "MAC") }
    ciphertext = parse_hex(ciphertext_groups.join, "ciphertext")
    mac = parse_hex(mac_groups.join, "MAC")
    unless mac.bytesize == MAC_BYTES
      raise ArgumentError, "MAC must be #{MAC_BYTES} bytes"
    end
    [page, ciphertext, mac]
  end

  def self.check_hex_group(group, label)
    return if group.match?(/\A[0-9a-fA-F]{1,8}\z/)
    raise ArgumentError, "#{label} group is not 1 to #{HEX_GROUP} hex characters"
  end
  private_class_method :check_hex_group

  def self.fetch_page(pad_data, pad_num)
    pages = pad_data["pads"]
    raise ArgumentError, "Pad file has no pages" unless pages.is_a?(Hash)
    page = pages[pad_num]
    raise ArgumentError, "Pad #{pad_num} does not exist" if page.nil?
    page
  end

  def self.refuse_unused_key(page, pad_num)
    if page["key"].to_s.strip.empty?
      raise ArgumentError, "Pad #{pad_num} key has been destroyed"
    end
  end

  def self.refuse_consumed_page(page, pad_num)
    return unless page["consumed"]
    consumed_date = page["epoch_date"] ? Time.at(page["epoch_date"]) : "an unknown time"
    raise ArgumentError, "Pad #{pad_num} has already been consumed on #{consumed_date}"
  end

  def self.retire_page(page)
    # The replacement file omits the key. Other copies, backups, and paper
    # printouts still have to be destroyed by hand.
    page["key"] = ""
    page["consumed"] = true
    page["epoch_date"] = Time.now.to_i
  end
end
