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
require "securerandom"
require "json"
require "time"
require "date"
require "number_station/otp"
require "number_station/pad_io"

module NumberStation
  def self.make_otp(pad_path, length, num_pads, agent_name = nil)
    path = pad_path || Dir.pwd
    len = length || 500
    num = num_pads || 500

    # Message capacity in bytes. Rounded so printed hex groups of 8 stay aligned.
    # Each stored page is this many bytes plus MAC_BYTES for the authenticator.
    len = round_up_to_multiple_of_4(len.to_i)

    # Generate date-based filename with uniqueness component
    date_str = Date.today.strftime("%Y-%m-%d")
    filename_base = if agent_name && !agent_name.empty?
                      "#{agent_name}-#{date_str}"
                    else
                      "one_time_pad-#{date_str}"
                    end
    
    # Ensure uniqueness: if file exists, add a counter
    filename = File.join(path, "#{filename_base}.json")
    counter = 1
    while File.exist?(filename)
      filename = File.join(path, "#{filename_base}-#{counter.to_s.rjust(3, '0')}.json")
      counter += 1
      # Safety check to prevent infinite loop
      raise StandardError, "Too many pad files with same date prefix: #{filename_base}" if counter > 999
    end
    
    # Generate a unique pad_id for internal use (using epoch timestamp + random)
    pad_id = generate_pad_id

    raise ArgumentError, "Number of pads must be positive" if num.to_i <= 0

    pads = generate_pads(num.to_i, len)
    pad_data = {
      id: pad_id,
      message_capacity: len,
      mac_bytes: MAC_BYTES,
      pads: pads
    }

    atomic_write(filename, pad_data.to_json)
    NumberStation.log.debug "Created one-time pad: #{filename}"
    filename
  end

  private

  def self.round_up_to_multiple_of_4(number)
    raise ArgumentError, "Pad length must be positive" if number <= 0
    ((number + 3) / 4) * 4
  end

  def self.generate_pad_id
    "#{Time.now.to_i}-#{SecureRandom.hex(4)}"
  end

  def self.generate_pads(num_pads, length)
    key_bytes = length + MAC_BYTES
    pads = {}
    0.upto(num_pads - 1) do |i|
      pads[i.to_s] = {
        "key" => SecureRandom.hex(key_bytes),
        "epoch_date" => nil,
        "consumed" => false
      }
    end
    pads
  end
  private_class_method :round_up_to_multiple_of_4, :generate_pad_id, :generate_pads
end