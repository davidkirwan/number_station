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

require "fcntl"
require "fileutils"
require "json"
require "securerandom"

module NumberStation
  def self.ensure_private_dir(path)
    created = FileUtils.mkdir_p(path)
    Array(created).each { |dir| File.chmod(0o700, dir) }
    path
  end

  def self.warn_key_copies(path)
    warn "Key material: #{path}. A page encrypts one message and its key is then destroyed. Destroy every other copy, including paper."
  end

  def self.atomic_write(path, contents, mode: 0o600)
    directory = File.dirname(path)
    tmp = File.join(directory, ".#{File.basename(path)}.#{Process.pid}.#{SecureRandom.hex(4)}.tmp")
    begin
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, mode) do |file|
        file.binmode
        file.write(contents)
        file.chmod(mode)
        file.fsync
      end
      File.chmod(mode, tmp)
      File.rename(tmp, path)
    rescue StandardError
      File.unlink(tmp) if File.exist?(tmp)
      raise
    end
    begin
      fsync_directory(directory)
    rescue SystemCallError => e
      warn "Directory fsync failed after writing #{path}: #{e.message}"
    end
  end

  def self.update_pad(pad_path)
    raise ArgumentError, "Pad file not found: #{pad_path}" unless File.exist?(pad_path)
    lock_path = "#{pad_path}.lock"
    File.open(lock_path, File::RDWR | File::CREAT, 0o600) do |lock|
      lock.chmod(0o600)
      lock.flock(File::LOCK_EX)
      data = JSON.parse(File.read(pad_path))
      result = yield data
      atomic_write(pad_path, JSON.generate(data))
      result
    end
  end

  def self.fsync_directory(directory)
    flags = File::RDONLY
    flags |= Fcntl::O_DIRECTORY if defined?(Fcntl::O_DIRECTORY)
    io = IO.new(IO.sysopen(directory, flags))
    io.fsync
  ensure
    io.close if io && !io.closed?
  end
  private_class_method :fsync_directory
end
