# frozen_string_literal: true

# Checks and rolls out the files that team eSyfo shares across repositories.
# See docs/shared-files.md.
#
#   ruby .github/scripts/shared-files.rb check [--repositories a,b]
#   ruby .github/scripts/shared-files.rb rollout [--apply] [--repositories a,b]
#   ruby .github/scripts/shared-files.rb list [--repositories a,b]
#
# Reads the token from GH_TOKEN. check exits 1 when a repository breaks a rule
# or cannot be read. rollout changes nothing without --apply. list prints the
# selected repository names, separated by commas, and needs no token.

require "json"
require "net/http"
require "optparse"
require "uri"
require "yaml"

module SharedFiles
  OWNER = "navikt"
  SELF = "#{OWNER}/teamesyfo-github-actions-workflows"
  ROOT = File.expand_path("../..", __dir__)
  MANIFEST = ".github/shared-files.yaml"
  TEMPLATE = "docs/templates/dependency-updates.instructions.md"
  TARGET = ".github/instructions/dependency-updates.instructions.md"
  ROLLOUT_BRANCH = "shared-files/dependency-updates-instructions"
  DEPENDABOT_PATHS = [".github/dependabot.yml", ".github/dependabot.yaml"].freeze
  BIOME_PATHS = ["biome.json", "biome.jsonc"].freeze
  INSTRUCTIONS = %r{\A\.github/instructions/(?:.+/)?[^/]+\.instructions\.md\z}.freeze
  MARKDOWN_EXCLUDES = ["!**/*.md", "!!**/*.md"].freeze
  TYPES_NODE = "@types/node"
  SEMVER_MAJOR = "version-update:semver-major"
  REPOSITORY_NAME = /\A[A-Za-z0-9._-]+\z/.freeze

  class Error < StandardError; end

  module_function

  def wanted?(path)
    DEPENDABOT_PATHS.include?(path) || BIOME_PATHS.include?(path) || path == TARGET || INSTRUCTIONS.match?(path)
  end

  # files maps each path in the repository that wanted? accepts to its
  # content. A path that is not in the map does not exist.
  def violations(files, template:)
    dependabot = DEPENDABOT_PATHS.find { |path| files.key?(path) }
    biome = BIOME_PATHS.find { |path| files.key?(path) }
    result = [managed_file_violation(files, template: template)].compact
    result.concat(dependabot_violations(dependabot, files[dependabot])) if dependabot
    result.concat(biome_violations(biome, files[biome])) if biome
    files.keys.grep(INSTRUCTIONS).sort.each { |path| result.concat(apply_to_violations(path, files[path])) }
    result
  end

  # The managed file must equal the template wherever it exists, and must
  # exist in every repository that Dependabot updates.
  def managed_file_violation(files, template:)
    if files.key?(TARGET)
      "`#{TARGET}` avviker fra malen." unless files[TARGET] == template
    elsif DEPENDABOT_PATHS.any? { |path| files.key?(path) }
      "`#{TARGET}` mangler."
    end
  end

  def dependabot_violations(path, content)
    config = YAML.safe_load(content, aliases: false)
    updates = config.is_a?(Hash) ? Array(config["updates"]) : []
    updates.select { |update| update.is_a?(Hash) && update["package-ecosystem"] == "npm" }
           .reject { |update| ignores_types_node_major?(update) }
           .map do |update|
      directories = Array(update["directories"] || update["directory"]).map { |dir| "`#{dir}`" }.join(", ")
      "`#{path}`: npm-oppdateringen for #{directories} ignorerer ikke major-versjoner av `#{TYPES_NODE}`."
    end
  rescue Psych::Exception => e
    ["`#{path}` kan ikke leses som YAML: #{e.message}"]
  end

  def ignores_types_node_major?(update)
    Array(update["ignore"]).any? do |rule|
      next false unless rule.is_a?(Hash) && File.fnmatch(rule["dependency-name"].to_s, TYPES_NODE)

      types = rule["update-types"]
      (types.nil? && rule["versions"].nil?) || Array(types).include?(SEMVER_MAJOR)
    end
  end

  # Biome 2.6 formats Markdown and turns `*` in front matter globs into `_`.
  def biome_violations(path, content)
    config = JSON.parse(strip_jsonc(content))
    return [] unless config.is_a?(Hash)
    return [] if config.dig("markdown", "formatter", "enabled") == false

    includes = config.dig("files", "includes")
    return [] if includes.is_a?(Array) && (includes & MARKDOWN_EXCLUDES).any?

    ["`#{path}`: `files.includes` mangler `!**/*.md`, så Biome kan ødelegge globber i Markdown-frontmatter."]
  rescue JSON::ParserError
    # The parser message quotes the file, and the summary of this public
    # repository must not show content from internal repositories.
    ["`#{path}` kan ikke leses som JSON."]
  end

  # Removes the comments and trailing commas that Biome accepts.
  def strip_jsonc(text)
    out = +""
    index = 0
    in_string = false
    while index < text.length
      char = text[index]
      if in_string
        out << char
        if char == "\\"
          out << text[index + 1].to_s
          index += 1
        elsif char == '"'
          in_string = false
        end
        index += 1
      elsif char == '"'
        in_string = true
        out << char
        index += 1
      elsif text[index, 2] == "//"
        index = text.index("\n", index) || text.length
      elsif text[index, 2] == "/*"
        index = (text.index("*/", index + 2) || text.length) + 2
      else
        out << char
        index += 1
      end
    end
    out.gsub(/"(?:\\.|[^"\\])*"|,(?=\s*[}\]])/) { |match| match.start_with?('"') ? match : "" }
  end

  def apply_to_violations(path, content)
    front = content[/\A---\r?\n(.*?)^---[ \t]*\r?$/m, 1]
    data = front && YAML.safe_load(front, aliases: false)
    value = data.is_a?(Hash) ? data["applyTo"] : nil
    return ["`#{path}` mangler `applyTo`."] unless value.is_a?(String) && !value.strip.empty?

    invalid = value.split(",").map(&:strip).select do |glob|
      glob.empty? || glob.include?("\\") || glob.split("/").any? { |segment| segment.start_with?("_.") }
    end
    return [] if invalid.empty?

    ["`#{path}`: ugyldige globber i `applyTo`: #{invalid.map { |glob| "`#{glob}`" }.join(', ')}."]
  rescue Psych::Exception => e
    ["`#{path}`: frontmatter kan ikke leses som YAML: #{e.message}"]
  end

  def repositories
    names = YAML.safe_load(File.read(File.join(ROOT, MANIFEST)), aliases: false)
    names = names["repositories"] if names.is_a?(Hash)
    unless names.is_a?(Array) && !names.empty? && names.all? { |name| name.is_a?(String) && REPOSITORY_NAME.match?(name) }
      raise Error, "#{MANIFEST}: repositories must be a list of repository names"
    end

    names
  end

  def template
    File.read(File.join(ROOT, TEMPLATE))
  end

  def decode(blob)
    raise Error, "ukjent koding av fil" unless blob && blob["encoding"] == "base64"

    blob["content"].unpack1("m").force_encoding(Encoding::UTF_8)
  end

  # Reads the files that the checks need from the default branch. Returns nil
  # for an archived repository.
  def fetch_files(github, name)
    repo = "/repos/#{OWNER}/#{name}"
    info = github.get(repo) or raise Error, "fant ikke repoet, eller tokenet har ikke tilgang"
    return nil if info["archived"]

    branch = info.fetch("default_branch")
    tree = github.get("#{repo}/git/trees/#{URI.encode_www_form_component(branch)}?recursive=1")
    raise Error, "fant ikke default-branchen #{branch}" unless tree
    raise Error, "fillisten er for stor" if tree["truncated"]

    blobs = tree.fetch("tree").select { |entry| entry["type"] == "blob" && wanted?(entry["path"]) }
    files = blobs.map { |entry| [entry["path"], decode(github.get("#{repo}/git/blobs/#{entry['sha']}"))] }.to_h
    [branch, files]
  end

  # Opens or updates one pull request per repository that replaces the managed
  # file with the template. It writes no other file.
  class Rollout
    def initialize(github, template:, source:)
      @github = github
      @template = template
      @source = source
    end

    def run(name, apply:)
      repo = "/repos/#{OWNER}/#{name}"
      branch, files = SharedFiles.fetch_files(@github, name)
      return "arkivert" unless files
      return "à jour" unless SharedFiles.managed_file_violation(files, template: @template)

      pull = Array(@github.get("#{repo}/pulls?state=open&head=#{OWNER}:#{ROLLOUT_BRANCH}")).first
      return update_pull(repo, pull, apply) if pull
      return "ville åpnet PR" unless apply

      head = @github.get("#{repo}/git/ref/heads/#{URI.encode_www_form_component(branch)}")
      raise Error, "fant ikke #{branch}" unless head

      sha = head.fetch("object").fetch("sha")
      # The branch belongs to the rollout. Without an open pull request it is
      # reset to the default branch.
      if @github.get("#{repo}/git/ref/heads/#{ROLLOUT_BRANCH}")
        @github.write("PATCH", "#{repo}/git/refs/heads/#{ROLLOUT_BRANCH}", "sha" => sha, "force" => true)
      else
        @github.write("POST", "#{repo}/git/refs", "ref" => "refs/heads/#{ROLLOUT_BRANCH}", "sha" => sha)
      end
      current = branch_file(repo)
      put_file(repo, current && current["sha"])
      @github.write("POST", "#{repo}/pulls", "title" => title, "head" => ROLLOUT_BRANCH, "base" => branch, "body" => body)
      "åpnet PR"
    end

    private

    def branch_file(repo)
      @github.get("#{repo}/contents/#{TARGET}?ref=#{ROLLOUT_BRANCH}")
    end

    def update_pull(repo, pull, apply)
      number = pull.fetch("number")
      current = branch_file(repo)
      return "PR ##{number} er allerede à jour" if current && SharedFiles.decode(current) == @template
      return "ville oppdatert PR ##{number}" unless apply

      put_file(repo, current && current["sha"])
      "oppdaterte PR ##{number}"
    end

    def put_file(repo, sha)
      body = { "message" => title, "content" => [@template].pack("m0"), "branch" => ROLLOUT_BRANCH }
      body["sha"] = sha if sha
      @github.write("PUT", "#{repo}/contents/#{TARGET}", body)
    end

    def title
      "chore: oppdater #{File.basename(TARGET)} fra felles mal"
    end

    def body
      <<~MD
        Denne PR-en er åpnet av utrullingen i #{SELF}. Den erstatter `#{TARGET}` med malen [`#{TEMPLATE}`](https://github.com/#{@source.sub('@', '/blob/')}/#{TEMPLATE}).

        Filen styres sentralt. Ikke rediger den her. Legg repospesifikke regler i en egen `.instructions.md`-fil med samme `applyTo`. Se [docs/shared-files.md](https://github.com/#{SELF}/blob/main/docs/shared-files.md).
      MD
    end
  end

  # A minimal GitHub REST client. get returns nil for 404.
  class GitHub
    API = URI("https://api.github.com")
    WRITES = { "POST" => Net::HTTP::Post, "PUT" => Net::HTTP::Put, "PATCH" => Net::HTTP::Patch }.freeze

    def initialize(token)
      raise Error, "GH_TOKEN er tom" if token.to_s.empty?

      @token = token
      @http = Net::HTTP.start(API.host, API.port, use_ssl: true, open_timeout: 10, read_timeout: 30)
    end

    def get(path)
      request(Net::HTTP::Get.new(path), allow_missing: true)
    end

    def write(method, path, body)
      req = WRITES.fetch(method).new(path)
      req.body = JSON.generate(body)
      request(req)
    end

    private

    def request(req, allow_missing: false)
      req["Authorization"] = "Bearer #{@token}"
      req["Accept"] = "application/vnd.github+json"
      req["X-GitHub-Api-Version"] = "2022-11-28"
      req["Content-Type"] = "application/json" if req.body
      response = @http.request(req)
      return nil if allow_missing && response.code == "404"
      raise Error, "#{req.method} #{req.path}: HTTP #{response.code}" unless response.code.start_with?("2")

      response.body.to_s.empty? ? {} : JSON.parse(response.body)
    rescue JSON::ParserError
      raise Error, "#{req.method} #{req.path}: svaret er ikke JSON"
    rescue IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => e
      raise Error, "#{req.method} #{req.path}: #{e.class}: #{e.message}"
    end
  end

  module_function

  def check(github, names)
    template = self.template
    failed = false
    lines = ["## Delte filer", ""]
    names.each do |name|
      begin
        _branch, files = fetch_files(github, name)
        found = files ? violations(files, template: template) : []
        lines << if files.nil? then "- ⏭️ #{name} er arkivert"
                 elsif found.empty? then "- ✅ #{name}"
                 else "- ❌ #{name}"
                 end
        found.each { |message| lines << "  - #{message}" }
        failed ||= found.any?
      rescue Error => e
        lines << "- ⚠️ #{name} kunne ikke sjekkes: #{e.message}"
        failed = true
      end
    end
    report(lines)
    failed ? 1 : 0
  end

  def rollout(github, names, apply:)
    sha = ENV["GITHUB_SHA"].to_s
    sha = `git -C #{ROOT} rev-parse HEAD`.strip if sha.empty?
    rollout = Rollout.new(github, template: template, source: "#{SELF}@#{sha}")
    failed = false
    lines = ["## Utrulling av #{File.basename(TARGET)}#{apply ? '' : ' (tørrkjøring)'}", ""]
    names.each do |name|
      begin
        lines << "- #{name}: #{rollout.run(name, apply: apply)}"
      rescue Error => e
        lines << "- ⚠️ #{name}: #{e.message}"
        failed = true
      end
    end
    report(lines)
    failed ? 1 : 0
  end

  def report(lines)
    text = lines.join("\n") + "\n"
    puts text
    summary = ENV["GITHUB_STEP_SUMMARY"].to_s
    File.write(summary, text, mode: "a") unless summary.empty?
  end

  def main(argv)
    command = argv.shift
    apply = false
    selected = []
    OptionParser.new do |opts|
      opts.on("--apply") { apply = true }
      opts.on("--repositories LIST") { |list| selected = list.split(/[\s,]+/).reject(&:empty?) }
    end.parse!(argv)
    raise Error, "usage: shared-files.rb check|rollout|list [--apply] [--repositories a,b]" unless %w[check rollout list].include?(command)
    raise Error, "--apply gjelder bare rollout" if apply && command != "rollout"

    names = repositories
    unless selected.empty?
      unknown = selected - names
      raise Error, "ikke i #{MANIFEST}: #{unknown.join(', ')}" unless unknown.empty?

      names = selected
    end

    if command == "list"
      puts names.join(",")
      return 0
    end

    github = GitHub.new(ENV["GH_TOKEN"])
    command == "check" ? check(github, names) : rollout(github, names, apply: apply)
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    exit SharedFiles.main(ARGV.dup)
  rescue SharedFiles::Error, OptionParser::ParseError => e
    warn "::error::#{e.message}"
    exit 2
  end
end
