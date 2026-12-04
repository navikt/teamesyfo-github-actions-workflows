# frozen_string_literal: true

# Checks and rolls out the files that team eSyfo shares across repositories.
# See docs/shared-files.md.
#
#   ruby .github/scripts/shared-files.rb check [--repositories a,b]
#   ruby .github/scripts/shared-files.rb rollout [--apply] [--repositories a,b]
#   ruby .github/scripts/shared-files.rb list [--repositories a,b]
#
# check and rollout read GH_TOKEN. SOURCE_TOKEN can supply separate read
# access to the template repository during apply. check exits 1 when
# a repository breaks a rule or cannot be read. rollout changes nothing without
# --apply. list prints the selected repository names, separated by commas.

require "digest"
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
  # applyTo globs from a repository are expanded only this far.
  MAX_ALTERNATIVES = 1000
  MAX_BRACES = 20
  REGULAR_FILE_MODES = %w[100644 100755].freeze

  class Error < StandardError; end
  class StopRun < Error; end

  # rule names the broken rule. message may quote the repository's files, so
  # it is shown only outside GitHub Actions.
  Violation = Struct.new(:rule, :message)

  # The default branch, the commit it pointed to when it was read, and the
  # files at that commit that the checks need.
  Snapshot = Struct.new(:branch, :sha, :files, :target)

  module_function

  # Quotes a value from a repository as inline code. Control characters and
  # backticks are escaped, so a value cannot add lines or Markdown to the
  # report.
  def code(value)
    "`#{value.to_s.gsub(/[[:cntrl:]`\\]/) { |char| format('\\u%04x', char.ord) }}`"
  end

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

  def managed_file_violation(files, template:)
    if !files.key?(TARGET)
      Violation.new("managed-file", "`#{TARGET}` mangler.")
    elsif files[TARGET] != template
      Violation.new("managed-file", "`#{TARGET}` avviker fra malen.")
    end
  end

  def dependabot_violations(path, content)
    config = YAML.safe_load(content, aliases: false)
    updates = config.is_a?(Hash) ? Array(config["updates"]) : []
    updates.select { |update| update.is_a?(Hash) && update["package-ecosystem"] == "npm" }
           .reject { |update| ignores_types_node_major?(update) }
           .map do |update|
      directories = Array(update["directories"] || update["directory"]).map { |dir| code(dir) }.join(", ")
      Violation.new("dependabot-types-node",
                    "#{code(path)}: npm-oppdateringen for #{directories} ignorerer ikke major-versjoner av #{code(TYPES_NODE)}.")
    end
  rescue Psych::Exception
    [Violation.new("dependabot-types-node", "#{code(path)} kan ikke leses som YAML.")]
  end

  # Every rule for @types/node must have update-types as a list when the key
  # is there, and at least one of them must cover major updates.
  def ignores_types_node_major?(update)
    rules = Array(update["ignore"]).select do |rule|
      rule.is_a?(Hash) && File.fnmatch(rule["dependency-name"].to_s, TYPES_NODE)
    end
    return false if rules.any? { |rule| rule.key?("update-types") && !rule["update-types"].is_a?(Array) }

    rules.any? do |rule|
      (!rule.key?("update-types") && !rule.key?("versions")) || Array(rule["update-types"]).include?(SEMVER_MAJOR)
    end
  end

  # Biome 2.6 formats Markdown and turns `*` in front matter globs into `_`.
  def biome_violations(path, content)
    config = JSON.parse(strip_jsonc(content))
    return [] if hash_dig(config, "markdown", "formatter", "enabled") == false

    includes = hash_dig(config, "files", "includes")
    return [] if includes.is_a?(Array) && (includes & MARKDOWN_EXCLUDES).any?

    [Violation.new("biome-markdown",
                   "#{code(path)}: `files.includes` mangler `!**/*.md`, så Biome kan ødelegge globber i Markdown-frontmatter.")]
  rescue JSON::ParserError
    [Violation.new("biome-markdown", "#{code(path)} kan ikke leses som JSON.")]
  end

  # Like Hash#dig, but gives nil instead of raising when a value on the way is
  # not an object.
  def hash_dig(value, *keys)
    keys.reduce(value) { |current, key| current.is_a?(Hash) ? current[key] : nil }
  end

  # Removes the comments and trailing commas that Biome accepts. A comment
  # becomes a space, so it cannot join two tokens, and a comma is removed only
  # when it follows a value.
  def strip_jsonc(text)
    without_comments = +""
    each_jsonc_token(text) do |kind, token|
      without_comments << (kind == :comment ? " " : token)
    end
    out = +""
    last = nil
    each_jsonc_token(without_comments) do |kind, token|
      if kind == :comma && without_comments[(out.length + 1)..-1].to_s =~ /\A\s*[}\]]/ && last && !"[{,".include?(last)
        out << " "
      else
        out << token
      end
      last = token.strip[-1] unless token.strip.empty?
    end
    out
  end

  # Yields the text as strings, comments, commas and other characters, so
  # each pass sees string contents as one token.
  def each_jsonc_token(text)
    index = 0
    while index < text.length
      if text[index] == '"'
        close = index + 1
        close += text[close] == "\\" ? 2 : 1 while close < text.length && text[close] != '"'
        raise JSON::ParserError, "unterminated string" if close >= text.length

        yield :string, text[index..close]
        index = close + 1
      elsif text[index, 2] == "//"
        close = text.index("\n", index) || text.length
        yield :comment, text[index...close]
        index = close
      elsif text[index, 2] == "/*"
        close = text.index("*/", index + 2) or raise JSON::ParserError, "unterminated comment"
        yield :comment, text[index...(close + 2)]
        index = close + 2
      else
        yield(text[index] == "," ? :comma : :other, text[index])
        index += 1
      end
    end
  end

  def apply_to_violations(path, content)
    front = content[/\A---\r?\n(.*?)^---[ \t]*\r?$/m, 1]
    data = front && YAML.safe_load(front, aliases: false)
    value = data.is_a?(Hash) ? data["applyTo"] : nil
    return [Violation.new("apply-to", "#{code(path)} mangler `applyTo`.")] unless value.is_a?(String) && !value.strip.empty?

    invalid = split_top_level(value).map(&:strip).reject do |glob|
      alternatives = glob.count("{") <= MAX_BRACES ? expand_braces(glob) : nil
      alternatives && alternatives.none? do |alternative|
        alternative.strip.empty? || alternative.include?("\\") ||
          alternative.split("/").any? { |segment| segment.start_with?("_.") }
      end
    end
    return [] if invalid.empty?

    globs = invalid.uniq.map { |glob| glob.empty? ? "(tom)" : code(glob) }.join(", ")
    [Violation.new("apply-to", "#{code(path)}: ugyldige globber i `applyTo`: #{globs}.")]
  rescue Psych::Exception
    [Violation.new("apply-to", "#{code(path)}: frontmatter kan ikke leses som YAML.")]
  end

  # Splits a list of globs on the commas that are not inside braces.
  def split_top_level(value)
    parts = [+""]
    depth = 0
    value.each_char do |char|
      depth += 1 if char == "{"
      depth -= 1 if char == "}"
      if char == "," && depth.zero?
        parts << +""
      else
        parts.last << char
      end
    end
    parts
  end

  # Returns every alternative of a glob with braces, for example a/b and a/c
  # for a/{b,c}. Returns nil when the braces do not match or there are more
  # than MAX_ALTERNATIVES alternatives, so the work stays bounded. The caller
  # limits the number of braces, which bounds the depth of the recursion.
  def expand_braces(glob, out = [])
    open = glob.index("{")
    unless open
      return nil if glob.include?("}")

      out << glob
      return out.length > MAX_ALTERNATIVES ? nil : out
    end

    depth = 0
    close = (open...glob.length).find do |index|
      depth += 1 if glob[index] == "{"
      depth -= 1 if glob[index] == "}"
      depth.zero?
    end
    return nil unless close

    split_top_level(glob[(open + 1)...close]).each do |choice|
      return nil unless expand_braces(glob[0...open] + choice + glob[(close + 1)..-1], out)
    end
    out
  end

  def repositories
    names = YAML.safe_load(File.read(File.join(ROOT, MANIFEST)), aliases: false)
    names = names["repositories"] if names.is_a?(Hash)
    unless names.is_a?(Array) && !names.empty? && names.all? { |name| name.is_a?(String) && REPOSITORY_NAME.match?(name) }
      raise Error, "#{MANIFEST}: repositories must be a list of repository names"
    end

    names
  end

  # Returns the names in the manifest when selection is nil or empty, and
  # otherwise the selected names, which must all be in the manifest.
  def select_repositories(selection)
    names = repositories
    return names if selection.to_s.empty?

    selected = selection.split(/[\s,]+/).reject(&:empty?)
    raise Error, "ugyldig utvalg av repoer" if selected.empty?

    unknown = selected - names
    raise Error, "ikke i #{MANIFEST}: #{unknown.join(', ')}" unless unknown.empty?

    selected.uniq
  end

  def template
    File.read(File.join(ROOT, TEMPLATE))
  end

  def decode(blob)
    raise Error, "ukjent koding av fil" unless blob.is_a?(Hash) && blob["encoding"] == "base64"

    blob["content"].to_s.unpack1("m").force_encoding(Encoding::UTF_8)
  end

  # Escapes a value for a query parameter.
  def escape(ref)
    URI.encode_www_form_component(ref)
  end

  # Escapes a branch name for a URL path. Slashes stay, because they separate
  # the parts of the ref in GitHub's ref and compare paths.
  def escape_path(ref)
    escape(ref).gsub("%2F", "/")
  end

  # Reads the files that the checks need from the default branch. A manifest
  # entry for an archived repository is an error, because the check could
  # otherwise never report it.
  def fetch_snapshot(github, name, managed_only: false)
    repo = "/repos/#{OWNER}/#{name}"
    info = github.get(repo) or raise Error, "fant ikke repoet, eller tokenet har ikke tilgang"
    raise Error, "repoet er arkivert; fjern det fra #{MANIFEST}" if info["archived"]

    branch = info.fetch("default_branch")
    ref = github.get("#{repo}/git/ref/heads/#{escape_path(branch)}")
    sha = hash_dig(ref, "object", "sha") or raise Error, "fant ikke default-branchen"
    tree = github.get("#{repo}/git/trees/#{sha}?recursive=1")
    raise Error, "fant ikke default-branchen" unless tree
    raise Error, "fillisten er for stor" if tree["truncated"]

    entries = tree.fetch("tree")
    target = managed_entry(entries)
    blobs = if managed_only
              [target].compact
            else
              entries.select { |entry| entry["type"] == "blob" && wanted?(entry["path"]) }
            end
    files = blobs.map { |entry| [entry["path"], decode(github.get("#{repo}/git/blobs/#{entry['sha']}"))] }.to_h
    Snapshot.new(branch, sha, files, target)
  end

  # Returns the tree entry of the managed file, or nil when the path is free.
  # Raises when the path is a directory, a symlink or a submodule, because
  # writing a file there would remove or replace something else.
  def managed_entry(entries)
    blocked = entries.any? { |entry| TARGET.start_with?("#{entry['path']}/") && entry["type"] != "tree" }
    raise Error, "en del av stien til #{TARGET} er ikke en mappe" if blocked

    target = entries.select { |entry| entry["path"] == TARGET || entry["path"].to_s.start_with?("#{TARGET}/") }
    return nil if target.empty?
    return target.first if target.length == 1 && target.first["path"] == TARGET && REGULAR_FILE_MODES.include?(target.first["mode"])

    raise Error, "#{TARGET} er ikke en vanlig fil"
  end

  # The two inputs must come from the same, current revision. Actions re-runs
  # keep the original checkout. Unrelated commits on the default branch are OK.
  def current_source_sha(github, template)
    repo = "/repos/#{SELF}"
    latest = github.get("#{repo}/commits?per_page=1")
    sha = latest.is_a?(Array) && hash_dig(latest.first, "sha")
    raise Error, "fant ikke gjeldende commit for malen" unless sha

    { TEMPLATE => template, MANIFEST => File.read(File.join(ROOT, MANIFEST)) }.each do |path, expected|
      file = github.get("#{repo}/contents/#{path}?ref=#{sha}")
      unless file && decode(file) == expected
        raise StopRun, "malen eller manifestet er endret. Start en ny kjøring fra default-branchen."
      end
    end
    sha
  end

  # Creates a new branch and PR. Existing branches are never moved or deleted.
  class Rollout
    def initialize(github, template:, source_github:)
      findings = SharedFiles.apply_to_violations(TEMPLATE, template)
      raise Error, findings.map(&:message).join(" ") unless findings.empty?

      @github = github
      @source_github = source_github
      @template = template
      @blob_sha = Digest::SHA1.hexdigest("blob #{template.bytesize}\0#{template}")
    end

    def run(name, apply:)
      repo = "/repos/#{OWNER}/#{name}"
      snapshot = SharedFiles.fetch_snapshot(@github, name, managed_only: true)
      raise Error, "default-branchen bruker allerede #{ROLLOUT_BRANCH}" if snapshot.branch == ROLLOUT_BRANCH

      pulls = open_pulls(repo)
      if snapshot.files[TARGET] == @template
        raise Error, "default-branchen har malen, men en PR fra #{ROLLOUT_BRANCH} er fortsatt åpen. Sjekk om den bør lukkes." if pulls.any?
        return "à jour"
      end
      if pulls.any?
        pull = pulls.first
        if pulls.one? && pull.dig("base", "ref") == snapshot.branch &&
           pull.dig("head", "repo", "full_name") == "#{OWNER}/#{name}" && template_diff?(repo, snapshot.sha, pull.dig("head", "sha"))
          return "en åpen PR foreslår gjeldende mal. Gjennomgå PR-en."
        end
        raise Error, "en eksisterende PR fra #{ROLLOUT_BRANCH} krever gjennomgang. Sjekk innhold og base før en ny utrulling."
      end
      if @github.get("#{repo}/git/ref/heads/#{ROLLOUT_BRANCH}")
        raise Error, "#{ROLLOUT_BRANCH} finnes uten åpen PR. Sjekk og rydd opp i branchen før en ny utrulling."
      end
      return "ville åpnet PR" unless apply

      source = SharedFiles.current_source_sha(@source_github, @template)
      commit = commit_template(repo, snapshot)
      raise Error, "commiten har ikke nøyaktig den forventede filendringen" unless template_diff?(repo, snapshot.sha, commit)

      # POST creates the ref atomically. A concurrent creator wins without our
      # run overwriting anything. Leave cleanup of every existing ref to its owner.
      @github.write("POST", "#{repo}/git/refs", "ref" => "refs/heads/#{ROLLOUT_BRANCH}", "sha" => commit)
      head = @github.get("#{repo}/git/ref/heads/#{ROLLOUT_BRANCH}")
      unless SharedFiles.hash_dig(head, "object", "sha") == commit && open_pulls(repo).empty? &&
             SharedFiles.hash_dig(@github.get(repo), "default_branch") == snapshot.branch
        raise Error, "branchen eller PR-ene endret seg. Kontroller #{ROLLOUT_BRANCH} før en ny kjøring."
      end
      created = @github.write("POST", "#{repo}/pulls", "title" => title, "head" => ROLLOUT_BRANCH,
                              "base" => snapshot.branch, "body" => body(source))
      # The PR endpoint accepts branch names. Check what GitHub actually opened.
      # Only a PR created by this very request can be closed here.
      unless created.dig("head", "sha") == commit && compatible_base?(repo, snapshot, created.fetch("base"), commit) &&
             SharedFiles.hash_dig(@github.get(repo), "default_branch") == snapshot.branch
        begin
          @github.write("PATCH", "#{repo}/pulls/#{created.fetch('number')}", "state" => "closed")
        rescue Error => e
          raise e.class, "head eller base endret seg og den nye PR-en kunne ikke lukkes. Kontroller og lukk den manuelt. #{e.message}"
        end
        raise Error, "head eller base endret seg under opprettelse. Den nye PR-en er lukket. Kontroller branchen."
      end
      "åpnet PR"
    end

    private

    def open_pulls(repo)
      pulls = @github.get("#{repo}/pulls?state=open&head=#{OWNER}:#{SharedFiles.escape(ROLLOUT_BRANCH)}")
      raise Error, "kunne ikke lese åpne PR-er" unless pulls.is_a?(Array)

      pulls
    end

    def compatible_base?(repo, snapshot, base, commit)
      return false unless base["ref"] == snapshot.branch && base["sha"]
      return true if base["sha"] == snapshot.sha

      # Our commit's only parent is snapshot.sha. If that parent is still the
      # merge base, the base branch has advanced from it. Check its actual
      # target as well: a three-dot diff alone misses changes on the base side.
      return false unless template_diff?(repo, base["sha"], commit, merge_base: snapshot.sha)

      tree = @github.get("#{repo}/git/trees/#{base['sha']}?recursive=1")
      return false unless tree && !tree["truncated"] && tree["tree"].is_a?(Array)

      target = SharedFiles.managed_entry(tree["tree"])
      target&.values_at("mode", "sha") == snapshot.target&.values_at("mode", "sha")
    rescue StopRun => e
      raise StopRun, "#{e.message} Kontroller den nyopprettede PR-en."
    rescue Error
      false
    end

    def template_diff?(repo, base, head, merge_base: nil)
      compare = @github.get("#{repo}/compare/#{base}...#{head}")
      return false if merge_base && SharedFiles.hash_dig(compare, "merge_base_commit", "sha") != merge_base

      files = SharedFiles.hash_dig(compare, "files")
      return false unless files.is_a?(Array) && files.one?

      file = files.first
      file["filename"] == TARGET && %w[added modified].include?(file["status"]) && file["sha"] == @blob_sha
    end

    def commit_template(repo, snapshot)
      parent = @github.get("#{repo}/git/commits/#{snapshot.sha}") or raise Error, "fant ikke commit"
      entry = { "path" => TARGET, "mode" => snapshot.target&.fetch("mode") || "100644", "type" => "blob", "content" => @template }
      tree = @github.write("POST", "#{repo}/git/trees", "base_tree" => parent.fetch("tree").fetch("sha"), "tree" => [entry])
      @github.write("POST", "#{repo}/git/commits",
                    "message" => title, "tree" => tree.fetch("sha"), "parents" => [snapshot.sha]).fetch("sha")
    end

    def title
      "chore: oppdater #{File.basename(TARGET)} fra felles mal"
    end

    def body(source)
      <<~MD
        Denne PR-en oppdaterer `#{TARGET}` fra [felles mal](https://github.com/#{SELF}/blob/#{source}/#{TEMPLATE}).

        Se gjennom reglene som diffen fjerner før merge. Flytt relevante repospesifikke regler til en egen `.instructions.md`-fil med samme `applyTo`. Se [veiledningen](https://github.com/#{SELF}/blob/#{source}/docs/shared-files.md).
      MD
    end
  end

  # A minimal GitHub REST client. get returns nil for 404. Errors name only
  # the method, because paths can name branches and files of repositories
  # that are not public, and the errors reach a public log.
  class GitHub
    API = URI("https://api.github.com")
    WRITES = { "POST" => Net::HTTP::Post, "PATCH" => Net::HTTP::Patch }.freeze

    def initialize(token, http: nil)
      raise Error, "GH_TOKEN er tom" if token.to_s.empty?

      @token = token
      @http = http || Net::HTTP.start(API.host, API.port, use_ssl: true, open_timeout: 10, read_timeout: 30)
    end

    def get(path)
      request(Net::HTTP::Get.new(path), allow_missing: true)
    end

    def write(method, path, body)
      # GitHub recommends at least a second between writes during bulk updates.
      sleep 1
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
      if response.code == "429" || (response.code == "403" &&
         (response["retry-after"] || response["x-ratelimit-remaining"] == "0" || response.body.to_s.match?(/rate limit/i)))
        raise StopRun, "GitHubs API-grense er nådd. Vent før du starter en ny kjøring."
      end
      raise Error, "GitHub #{req.method}: HTTP #{response.code}" unless response.code.start_with?("2")

      response.body.to_s.empty? ? {} : JSON.parse(response.body)
    rescue JSON::ParserError
      raise Error, "GitHub #{req.method}: svaret er ikke JSON"
    rescue IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => e
      raise Error, "GitHub #{req.method}: #{e.class}"
    end
  end

  module_function

  # The output goes to the log and job summary of a public repository, so a
  # repository that is not public gets only the names of the broken rules.
  # The log and job summary in GitHub Actions are public, and a repository can
  # change visibility while it is read, so a run in Actions shows only the
  # names of the broken rules. A local run shows the details.
  def check(github, names, template: self.template, details: !ENV.key?("GITHUB_ACTIONS"))
    failed = false
    lines = ["## Delte filer", ""]
    names.each do |name|
      begin
        snapshot = fetch_snapshot(github, name)
        found = violations(snapshot.files, template: template)
        lines << (found.empty? ? "- ✅ #{name}" : "- ❌ #{name}")
        if details
          found.each { |violation| lines << "  - #{violation.message}" }
        else
          found.map(&:rule).uniq.each { |rule| lines << "  - regel `#{rule}`" }
        end
        failed ||= found.any?
      rescue StopRun => e
        lines << "- ⚠️ #{name}: #{e.message} Sjekken er stoppet."
        failed = true
        break
      rescue Error => e
        lines << "- ⚠️ #{name} kunne ikke sjekkes: #{e.message}"
        failed = true
      rescue StandardError, SystemStackError => e
        lines << "- ⚠️ #{name} kunne ikke sjekkes: #{e.class}"
        failed = true
      end
    end
    report(lines)
    failed ? 1 : 0
  end

  def rollout(github, names, apply:, source_github: github)
    rollout = Rollout.new(github, template: template, source_github: source_github)
    failed = false
    lines = ["## Utrulling av #{File.basename(TARGET)}#{apply ? '' : ' (tørrkjøring)'}", ""]
    names.each do |name|
      begin
        lines << "- #{name}: #{rollout.run(name, apply: apply)}"
      rescue StopRun => e
        lines << "- ⚠️ #{name}: #{e.message} Utrullingen er stoppet."
        failed = true
        break
      rescue Error => e
        lines << "- ⚠️ #{name}: #{e.message}"
        failed = true
      rescue StandardError, SystemStackError => e
        lines << "- ⚠️ #{name}: #{e.class}"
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
    selection = nil
    OptionParser.new do |opts|
      opts.on("--apply") { apply = true }
      opts.on("--repositories LIST") { |list| selection = list }
    end.parse!(argv)
    unless %w[check rollout list].include?(command) && argv.empty?
      raise Error, "usage: shared-files.rb check|rollout|list [--apply] [--repositories a,b]"
    end
    raise Error, "--apply gjelder bare rollout" if apply && command != "rollout"

    names = select_repositories(selection)
    case command
    when "list"
      puts names.join(",")
      0
    when "check" then check(GitHub.new(ENV["GH_TOKEN"]), names)
    else
      github = GitHub.new(ENV["GH_TOKEN"])
      source = apply && ENV["SOURCE_TOKEN"] ? GitHub.new(ENV["SOURCE_TOKEN"]) : github
      rollout(github, names, apply: apply, source_github: source)
    end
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
