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

require "number_station/otp"
require "number_station/pad_io"

module NumberStation
  def self.decrypt_message(message, pad_path, pad_num, message_file_path = nil, output_path: nil)
    pad_num = normalize_pad_num(pad_num)
    header_page, ciphertext, mac = parse_armored(message)
    unless header_page == pad_num
      raise ArgumentError, "Message is for page #{header_page}, not page #{pad_num}. The pad file was left unchanged."
    end

    update_pad(pad_path) do |pad_data|
      page = fetch_page(pad_data, pad_num)
      refuse_unused_key(page, pad_num)
      enc_key, mac_key = split_key(page["key"])
      if ciphertext.bytesize > enc_key.bytesize
        raise ArgumentError, "Ciphertext is longer than page #{pad_num}. The page was left unchanged."
      end
      expected = authenticator(mac_key, ciphertext)
      unless fixed_length_equal?(expected, mac)
        raise ArgumentError, "Authenticator does not match page #{pad_num}. The page was left unchanged."
      end
      plain = xor_bytes(ciphertext, enc_key)
      plaintext = bytes_to_plaintext(plain)
      write_decrypted_file(pad_num, plaintext, message_file_path, output_path: output_path)
      retire_page(page)
      plaintext
    end
  end

  def self.write_decrypted_file(pad_num, decrypted_content, message_file_path = nil, output_path: nil)
    unless message_file_path || output_path
      NumberStation.log.debug "Decrypted message (not saving to file)"
      return
    end

    destination = output_path || decrypted_filename(pad_num, message_file_path)
    NumberStation.log.info "Writing decrypted message to file #{destination}"
    atomic_write(destination, decrypted_content)
    destination
  rescue StandardError => e
    NumberStation.log.error "Failed to write decrypted file: #{e.message}"
    raise
  end

  def self.decrypted_filename(pad_num, message_file_path)
    encrypted_filename = File.basename(message_file_path)
    name = if encrypted_filename.match(/^(.+?)_(.+?)_pad(\d+)_encrypted\.txt$/)
      "#{Regexp.last_match(1)}_#{Regexp.last_match(2)}_pad#{Regexp.last_match(3)}_decrypted.txt"
    else
      "pad#{pad_num}_decrypted.txt"
    end
    File.join(File.dirname(message_file_path), name)
  end
  private_class_method :decrypted_filename
end
