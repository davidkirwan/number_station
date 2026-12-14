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

module NumberStation
  # Path to a file shipped in the gem's resources directory.
  # Works in a checkout and in an installed gem, because both keep
  # resources/ next to lib/.
  def self.resource_path(name)
    base = File.expand_path("../../resources", __dir__)
    path = File.expand_path(name.to_s, base)
    unless path.start_with?(base + File::SEPARATOR)
      raise ArgumentError, "Resource #{name.inspect} is outside the resources directory"
    end
    path
  end
end
