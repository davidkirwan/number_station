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
require "number_station/paths"

module NumberStation
  def self.encrypt_message(message, pad_path, pad_num, message_file_path = nil, output_path: nil)
    pad_num = normalize_pad_num(pad_num)
    message_bytes = plaintext_bytes(message)
    NumberStation.log.debug "message length: #{message_bytes.bytesize}"

    update_pad(pad_path) do |pad_data|
      page = fetch_page(pad_data, pad_num)
      refuse_unused_key(page, pad_num)
      refuse_consumed_page(page, pad_num)
      enc_key, mac_key = split_key(page["key"])
      if message_bytes.bytesize > enc_key.bytesize
        raise ArgumentError, "Message is #{message_bytes.bytesize} bytes and page #{pad_num} can encrypt #{enc_key.bytesize} bytes. The page was left unchanged."
      end
      ciphertext = xor_bytes(message_bytes, enc_key)
      mac = authenticator(mac_key, ciphertext)
      armored = format_armored(pad_num, ciphertext, mac)
      write_encrypted_file(pad_path, pad_num, armored, message_file_path, output_path: output_path)
      retire_page(page)
      armored
    end
  end

  def self.write_encrypted_file(pad_path, pad_num, encrypted_content, message_file_path = nil, output_path: nil)
    destination = output_path || encrypted_filename(pad_path, pad_num)

    if message_file_path || output_path
      NumberStation.log.info "Writing encrypted message to file #{destination}"
      atomic_write(destination, encrypted_content)
    else
      NumberStation.log.debug "Encrypted message (not saving to file): #{destination}"
    end
    destination
  rescue StandardError => e
    NumberStation.log.error "Failed to write encrypted file: #{e.message}"
    raise
  end

  def self.encrypted_filename(pad_path, pad_num)
    agent_name = extract_agent_name_from_path(pad_path)
    pad_basename = File.basename(pad_path, ".json")
    if agent_name && !agent_name.empty?
      "#{agent_name}_#{pad_basename}_pad#{pad_num}_encrypted.txt"
    else
      "#{pad_basename}_pad#{pad_num}_encrypted.txt"
    end
  end
  private_class_method :encrypted_filename

  def self.extract_agent_name_from_path(pad_path)
    normalized_path = File.expand_path(pad_path)
    pads_dir = File.expand_path(NumberStation.pads_directory)

    if normalized_path.start_with?(pads_dir + File::SEPARATOR)
      relative_path = normalized_path.sub(pads_dir + File::SEPARATOR, "")
      path_parts = relative_path.split(File::SEPARATOR)
      if path_parts.length > 1
        agent_name = path_parts.first
        return agent_name if File.directory?(File.join(pads_dir, agent_name))
      end
    end

    pad_basename = File.basename(pad_path, ".json")
    if pad_basename.match?(/^([\w-]+)-\d{4}-\d{2}-\d{2}(-\d{3})?$/)
      return $1
    end

    nil
  end
end
