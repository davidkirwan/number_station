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

require "date"
require "fileutils"
require "json"
require "number_station"

module NumberStation
  # Library entry points for the MCP server. These methods talk to the
  # station directory and return counts, paths, and message text. Page keys
  # and handler codewords stay in the files.
  module Station
    AGENT_NAME = /\A[A-Za-z][A-Za-z0-9_-]*\z/

    # Pad, config, and cipher helpers are defined on NumberStation.
    def self.method_missing(name, *args, **kwargs, &block)
      if NumberStation.respond_to?(name)
        NumberStation.public_send(name, *args, **kwargs, &block)
      else
        super
      end
    end

    def self.respond_to_missing?(name, include_private = false)
      NumberStation.respond_to?(name) || super
    end

    def self.load_config!
      path = File.join(NumberStation.station_home, "conf.yaml")
      unless File.file?(path)
        raise ArgumentError, "Station config not found: #{path}"
      end
      ConfigReader.load_config(path)
    end

    def self.list_agents
      load_config!
      agent_list.map { |agent| public_agent(agent) }
    end

    def self.create_agent(name, location: nil, handler_codeword: nil)
      load_config!
      checked = validate_agent_name!(name)
      if find_agent_by_name(checked)
        raise ArgumentError, "Agent '#{checked}' already exists"
      end

      record = {
        "name" => checked,
        "location" => location,
        "handler_codeword" => handler_codeword,
        "start_date" => nil,
        "end_date" => nil,
        "active" => false
      }
      replace_agents(agent_list.map { |agent| agent.dup } << record)
      public_agent(record)
    end

    def self.activate_agent(name, start_date: nil, end_date: nil)
      load_config!
      checked = validate_agent_name!(name)
      raise ArgumentError, "Agent '#{checked}' not found" unless find_agent_by_name(checked)

      agents = agent_list.map { |agent| agent.dup }
      record = agents.find { |agent| agent["name"] == checked }
      record["active"] = true
      record["start_date"] = iso_date(start_date, default: Date.today).to_s
      record["end_date"] = renewal_date(record["start_date"], end_date)
      replace_agents(agents)
      public_agent(record)
    end

    def self.station_clock
      now = Time.now
      {
        "today" => Date.today.to_s,
        "timezone" => now.zone,
        "utc_offset_seconds" => now.utc_offset
      }
    end

    def self.pad_stats
      load_config!
      root = pads_directory
      return [] unless Dir.exist?(root)

      rows = stats_for(root, nil)
      Dir.children(root).sort.each do |entry|
        next if entry.start_with?(".")
        path = File.join(root, entry)
        next unless File.directory?(path)
        rows.concat(stats_for(path, entry))
      end
      rows
    end

    def self.issue_book(agent:, pages: 500, length: 500)
      load_config!
      name = validate_agent_name!(agent)
      raise ArgumentError, "Agent '#{name}' not found" unless find_agent_by_name(name)

      directory = File.join(pads_directory, name)
      ensure_private_dir(directory)
      sender = make_otp(directory, positive_integer(length, "length"), positive_integer(pages, "pages"), name)
      agent_book = sender.sub(/\.json\z/, ".agent.json")
      if File.exist?(agent_book)
        raise ArgumentError, "Agent book already exists: #{agent_book}. The sender book was left unused at #{sender}"
      end

      FileUtils.cp(sender, agent_book)
      File.chmod(0o600, agent_book)
      book = JSON.parse(File.read(sender))
      warn_key_copies(sender)
      {
        "sender_book" => sender,
        "agent_book" => agent_book,
        "pages" => book.fetch("pads").size,
        "message_capacity" => book["message_capacity"]
      }
    end

    def self.encrypt(book:, page:, message: nil, message_file: nil)
      load_config!
      book_path = book_file!(book)
      text = read_message(message, message_file)
      page_label = normalize_pad_num(page)
      output = File.join(File.dirname(book_path), "#{File.basename(book_path, ".json")}_pad#{page_label}_encrypted.txt")
      inside_station(output)
      explain_consumed_page!(book_path, page_label)
      ciphertext = encrypt_message(text, book_path, page_label, output_path: output)
      pair = book_pair(book_path)
      {
        "ciphertext_path" => output,
        "page" => page_label,
        "bytes" => plaintext_bytes(text).bytesize,
        "ciphertext" => ciphertext,
        "agent_book" => pair["agent_book"],
        "agent_page_unused" => page_state(pair["agent_book"], page_label) == "unused"
      }
    end

    def self.encrypt_for_agent(agent:, message: nil, message_file: nil)
      load_config!
      name = require_agent!(agent)
      found = find_next_available_pad(nil, nil, true, name)
      encrypt(book: found[:pad_path], page: found[:pad_num], message: message, message_file: message_file).merge("agent" => name)
    end

    def self.decrypt(book:, page:, ciphertext: nil, ciphertext_file: nil)
      load_config!
      book_path = book_file!(book)
      page_label = normalize_pad_num(page)
      armored, output = read_ciphertext(ciphertext, ciphertext_file, book_path, page_label)
      inside_station(output)
      explain_consumed_page!(book_path, page_label)
      plaintext = decrypt_message(armored, book_path, page_label, output_path: output)
      {
        "plaintext_path" => output,
        "plaintext" => plaintext,
        "page" => page_label
      }
    end

    def self.decrypt_from_agent(agent:, ciphertext: nil, ciphertext_file: nil)
      load_config!
      name = require_agent!(agent)
      armored = armor_text(ciphertext, ciphertext_file)
      page_label, = parse_armored(armored)
      books = sender_books_for(name)
      if books.empty?
        raise ArgumentError, "No sender book found for agent '#{name}'. The agent copy was not used."
      end

      unused = books.select { |path| page_state(path, page_label) == "unused" }
      unused.each do |path|
        result = decrypt(book: path, page: page_label, ciphertext: armored)
        return result.merge("agent" => name, "book" => path, "agent_book" => book_pair(path)["agent_book"])
      rescue ArgumentError => error
        raise unless error.message.include?("Authenticator does not match")
      end

      raise ArgumentError, inbound_failure(name, page_label, books)
    end

    def self.export_book(book:, format:)
      load_config!
      book_path = book_file!(book)
      path = case format.to_s
      when "asciidoc"
        write_asciidoc(book_path)
      when "latex"
        write_latex(book_path)
      when "pdf"
        write_pdf(book_path)
      else
        raise ArgumentError, "Format must be asciidoc, latex, or pdf"
      end
      warn_key_copies(path)
      { "path" => path, "format" => format.to_s }
    end

    def self.public_agent(agent)
      {
        "name" => agent["name"],
        "location" => agent["location"],
        "active" => agent["active"] == true,
        "start_date" => agent["start_date"]&.to_s,
        "end_date" => agent["end_date"]&.to_s
      }
    end

    def self.replace_agents(agents)
      config = data.dup
      config["agent_list"] = agents
      ConfigReader.save_config(config)
    end

    def self.require_agent!(name)
      checked = validate_agent_name!(name)
      raise ArgumentError, "Agent '#{checked}' not found" unless find_agent_by_name(checked)
      checked
    end

    def self.iso_date(value, default: nil)
      text = value.to_s.strip
      return default if text.empty? && default
      raise ArgumentError, "Date must be YYYY-MM-DD." unless text.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      Date.iso8601(text)
    rescue Date::Error
      raise ArgumentError, "Date must be YYYY-MM-DD."
    end

    def self.renewal_date(start_text, end_date)
      return nil if end_date.nil? || end_date.to_s.strip.empty?
      finish = iso_date(end_date)
      if finish < Date.iso8601(start_text)
        raise ArgumentError, "End date must be on or after the start date."
      end
      finish.to_s
    end

    def self.book_pair(path)
      full = book_file!(path)
      if full.end_with?(".agent.json")
        { "sender_book" => full.sub(/\.agent\.json\z/, ".json"), "agent_book" => full }
      else
        { "sender_book" => full, "agent_book" => full.sub(/\.json\z/, ".agent.json") }
      end
    end

    def self.page_state(path, page_label)
      return "missing" unless File.file?(path)
      page = JSON.parse(File.read(path)).dig("pads", page_label.to_s)
      return "missing" unless page.is_a?(Hash)
      page["consumed"] ? "consumed" : "unused"
    rescue JSON::ParserError
      "missing"
    end

    def self.explain_consumed_page!(book_path, page_label)
      return unless page_state(book_path, page_label) == "consumed"
      pair = book_pair(book_path)
      role = book_path.end_with?(".agent.json") ? "agent" : "sender"
      other_path = role == "sender" ? pair["agent_book"] : pair["sender_book"]
      other_role = role == "sender" ? "agent" : "sender"
      other_state = page_state(other_path, page_label)
      raise ArgumentError, "Page #{page_label} of the #{role} book #{book_path} is consumed. The #{other_role} copy #{other_path} has page #{page_label} #{other_state}. The station does not use the agent copy for this operation."
    end

    def self.sender_books_for(agent_name)
      directory = File.join(pads_directory, agent_name)
      return [] unless Dir.exist?(directory)
      select_pad_files(directory)
    end

    def self.armor_text(ciphertext, ciphertext_file)
      if !ciphertext.nil? && !ciphertext_file.nil?
        raise ArgumentError, "Provide ciphertext or a ciphertext file"
      end
      if ciphertext_file
        source = inside_station(ciphertext_file)
        raise ArgumentError, "Ciphertext file not found: #{ciphertext_file}" unless File.file?(source)
        return File.read(source)
      end
      raise ArgumentError, "Provide ciphertext or a ciphertext file" if ciphertext.nil?
      ciphertext.to_s
    end

    def self.inbound_failure(agent_name, page_label, books)
      details = books.map { |path|
        pair = book_pair(path)
        "Sender book #{path} has page #{page_label} #{page_state(path, page_label)}. Agent copy #{pair["agent_book"]} has page #{page_label} #{page_state(pair["agent_book"], page_label)}."
      }
      "Page #{page_label} for agent #{agent_name} did not match an unused sender book. #{details.join(" ")} The agent copy was not used."
    end

    def self.validate_agent_name!(name)
      text = name.to_s
      unless text.match?(AGENT_NAME)
        raise ArgumentError, "Agent name must start with a letter and contain only letters, digits, underscores, and hyphens"
      end
      text
    end

    def self.positive_integer(value, label)
      begin
        number = Integer(value)
      rescue TypeError, ArgumentError
        raise ArgumentError, "#{label} must be a positive integer"
      end
      raise ArgumentError, "#{label} must be positive" unless number.positive?
      number
    end

    def self.stats_for(directory, agent)
      examine_pads(directory).map do |info|
        filename = info[:filename].to_s
        row = {
          "path" => File.join(directory, filename),
          "agent" => agent,
          "role" => filename.include?(".agent.json") ? "agent" : "sender",
          "filename" => info[:filename],
          "pad_id" => info[:pad_id],
          "max_message_length" => info[:max_message_length],
          "total_pads" => info[:total_pads],
          "unconsumed_pads" => info[:unconsumed_pads],
          "consumed_pads" => info[:consumed_pads],
          "unused_pages" => info[:unused_pages] || [],
          "consumed_pages" => info[:consumed_pages] || []
        }
        row["error"] = info[:error] if info[:error]
        row
      end
    end

    def self.station_root
      root = station_home
      raise ArgumentError, "Station directory does not exist: #{root}" unless File.directory?(root)
      File.realpath(root)
    end

    def self.inside_station(path)
      root = station_root
      candidate = File.expand_path(path.to_s, root)
      resolved = if File.exist?(candidate)
        File.realpath(candidate)
      else
        parent = File.dirname(candidate)
        raise ArgumentError, "Path is outside the station: #{path}" unless File.directory?(parent)
        File.join(File.realpath(parent), File.basename(candidate))
      end
      unless resolved == root || resolved.start_with?(root + File::SEPARATOR)
        raise ArgumentError, "Path is outside the station: #{path}"
      end
      resolved
    end

    def self.book_file!(path)
      full = inside_station(path)
      raise ArgumentError, "Pad file not found: #{path}" unless File.file?(full)
      full
    end

    def self.read_message(message, message_file)
      if !message.nil? && !message_file.nil?
        raise ArgumentError, "Provide a message or a message file"
      end
      return File.read(inside_station(message_file)) if message_file
      return message.to_s unless message.nil?
      raise ArgumentError, "Provide a message or a message file"
    end

    def self.read_ciphertext(ciphertext, ciphertext_file, book_path, page_label)
      if !ciphertext.nil? && !ciphertext_file.nil?
        raise ArgumentError, "Provide ciphertext or a ciphertext file"
      end
      if ciphertext_file
        source = inside_station(ciphertext_file)
        raise ArgumentError, "Ciphertext file not found: #{ciphertext_file}" unless File.file?(source)
        return [File.read(source), decrypted_output_beside(source, page_label)]
      end
      raise ArgumentError, "Provide ciphertext or a ciphertext file" if ciphertext.nil?
      [ciphertext.to_s, File.join(File.dirname(book_path), "pad#{page_label}_decrypted.txt")]
    end

    def self.decrypted_output_beside(source, page_label)
      base = File.basename(source)
      name = if base.end_with?("_encrypted.txt")
        base.sub(/_encrypted\.txt\z/, "_decrypted.txt")
      else
        "pad#{page_label}_decrypted.txt"
      end
      File.join(File.dirname(source), name)
    end

    def self.load_pages(path)
      data = JSON.parse(File.read(path))
      pads = data["pads"]
      raise ArgumentError, "No pads found in file: #{path}" unless pads.is_a?(Hash) && !pads.empty?
      [File.basename(path, File.extname(path)), pads]
    end

    def self.write_asciidoc(book_path)
      title, pads = load_pages(book_path)
      lines = ["= One-Time Pad: #{title}", ""]
      pads.sort_by { |key, _| key.to_i }.each do |pad_num, pad_info|
        lines << "== Pad #{pad_num}"
        lines << ""
        lines << "[source]"
        lines << "----"
        lines << group_hex(pad_info["key"])
        lines << "----"
        lines << ""
        if pad_num.to_i.odd?
          lines << "<<<"
          lines << ""
        end
      end
      output = File.join(File.dirname(book_path), "#{title}.asciidoc")
      inside_station(output)
      atomic_write(output, lines.join("\n"))
      output
    end

    def self.write_latex(book_path)
      title, pads = load_pages(book_path)
      lines = latex_preamble(title)
      pads.sort_by { |key, _| key.to_i }.each_slice(4).with_index do |group, index|
        lines << "\\newpage" << "" if index.positive?
        lines.concat(latex_row(group[0], group[1]))
        lines << "" << "\\\\[1cm]" << ""
        lines.concat(latex_row(group[2], group[3]))
        lines << ""
      end
      lines << "\\end{document}"
      output = File.join(File.dirname(book_path), "#{title}.tex")
      inside_station(output)
      atomic_write(output, lines.join("\n"))
      output
    end

    def self.latex_preamble(title)
      [
        "\\documentclass[10pt]{article}",
        "\\usepackage[utf8]{inputenc}",
        "\\usepackage[landscape,margin=0.5in]{geometry}",
        "\\usepackage{fancyhdr}",
        "\\usepackage{listings}",
        "\\lstset{",
        "  basicstyle=\\ttfamily\\small,",
        "  breaklines=true,",
        "  breakatwhitespace=false,",
        "  columns=fullflexible,",
        "  frame=none,",
        "  showstringspaces=false",
        "}",
        "\\pagestyle{fancy}",
        "\\fancyhf{}",
        "\\fancyfoot[C]{One-Time Pad: #{title}}",
        "\\renewcommand{\\headrulewidth}{0pt}",
        "\\renewcommand{\\footrulewidth}{0pt}",
        "\\begin{document}",
        ""
      ]
    end

    def self.latex_row(left, right)
      lines = ["\\noindent", "\\begin{minipage}[t]{0.48\\textwidth}", "\\vspace{0pt}"]
      lines.concat(latex_quadrant(left))
      lines << "\\end{minipage}" << "\\hfill" << "\\begin{minipage}[t]{0.48\\textwidth}" << "\\vspace{0pt}"
      lines.concat(latex_quadrant(right))
      lines << "\\end{minipage}"
      lines
    end

    def self.latex_quadrant(entry)
      return [] unless entry
      pad_num, pad_info = entry
      [
        "\\textbf{Pad #{pad_num}}\\\\",
        "\\begin{lstlisting}",
        group_hex(pad_info["key"]),
        "\\end{lstlisting}"
      ]
    end

    def self.write_pdf(book_path)
      asciidoc = write_asciidoc(book_path)
      if executable?("asciidoctor-pdf")
        pdf = asciidoc.sub(/\.asciidoc\z/, ".pdf")
        ok = system("asciidoctor-pdf", asciidoc, "-o", pdf)
        unless ok && File.file?(pdf)
          raise ArgumentError, "PDF conversion failed. The AsciiDoc source was left at #{asciidoc}"
        end
        File.chmod(0o600, pdf)
        return pdf
      end

      if executable?("pdflatex")
        tex = write_latex(book_path)
        directory = File.dirname(tex)
        basename = File.basename(tex)
        ok = system("pdflatex", "-interaction=nonstopmode", "-halt-on-error", basename, chdir: directory)
        pdf = File.join(directory, basename.sub(/\.tex\z/, ".pdf"))
        unless ok && File.file?(pdf)
          raise ArgumentError, "PDF conversion failed. The LaTeX source was left at #{tex}"
        end
        File.chmod(0o600, pdf)
        return pdf
      end

      raise ArgumentError, "asciidoctor-pdf is not available. The AsciiDoc source was left at #{asciidoc}"
    end

    def self.executable?(name)
      return false if name.include?(File::SEPARATOR) || name.empty?
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |directory|
        next false if directory.empty?
        file = File.join(directory, name)
        File.file?(file) && File.executable?(file)
      end
    end

    private_class_method :public_agent, :replace_agents, :require_agent!, :iso_date, :renewal_date,
      :validate_agent_name!, :positive_integer, :stats_for, :station_root, :inside_station,
      :book_file!, :book_pair, :page_state, :explain_consumed_page!, :sender_books_for,
      :armor_text, :inbound_failure, :read_message, :read_ciphertext, :decrypted_output_beside,
      :load_pages, :write_asciidoc, :write_latex, :latex_preamble, :latex_row, :latex_quadrant,
      :write_pdf, :executable?
  end
end
