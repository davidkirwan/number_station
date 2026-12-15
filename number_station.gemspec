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

require_relative "lib/number_station/version"

Gem::Specification.new do |spec|
  spec.name          = "number_station"
  spec.version       = NumberStation::VERSION
  spec.authors       = ["David Kirwan"]
  spec.email         = ["davidkirwanirl@gmail.com"]
  spec.license       = "GPL-3.0-or-later"
  spec.required_ruby_version = ">= 3.2"

  spec.summary       = "Run your own number station!"
  spec.description   = "A collection of utilities to aid in running your own number station!"
  spec.homepage      = "https://github.com/davidkirwan/number_station"

  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/master/CHANGELOG.asciidoc"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"

  spec.files = Dir.chdir(__dir__) do
    shipped = Dir.glob("{bin,lib,resources}/**/*").select { |path| File.file?(path) }
    shipped + %w[README.asciidoc COPYING.asciidoc CHANGELOG.asciidoc]
  end
  spec.bindir        = "bin"
  spec.executables   = ["number_station", "number_station-mcp"]
  spec.require_paths = ["lib"]

  spec.add_dependency "logger", ">= 1.4"
  spec.add_dependency "mcp", "~> 1.0"
  spec.add_dependency "puma", "~> 7.0"
  spec.add_dependency "rack", "~> 3.1"
  spec.add_dependency "thor", "~> 1.5"

  spec.add_development_dependency "minitest", ">= 5.0"
end
