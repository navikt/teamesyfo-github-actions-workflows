# frozen_string_literal: true

require "minitest/autorun"
require_relative "shared-files"

# Answers GET requests from a fixed map and records every write.
class FakeGitHub
  attr_reader :writes

  def initialize(responses)
    @responses = responses
    @writes = []
  end

  def get(path)
    @responses.fetch(path) { nil }
  end

  def write(method, path, body)
    @writes << [method, path, body]
    {}
  end
end

def blob(content)
  { "content" => [content].pack("m"), "encoding" => "base64" }
end

# GET responses for a repository whose default branch main has these files.
def repository_responses(name, files, visibility: "public")
  repo = "/repos/navikt/#{name}"
  responses = {
    repo => { "default_branch" => "main", "archived" => false, "visibility" => visibility,
              "private" => visibility == "private" },
    "#{repo}/git/trees/main?recursive=1" => {
      "tree" => files.keys.each_with_index.map { |path, i| { "path" => path, "type" => "blob", "sha" => "#{name}-#{i}" } },
      "truncated" => false,
    },
  }
  files.values.each_with_index { |content, i| responses["#{repo}/git/blobs/#{name}-#{i}"] = blob(content) }
  responses
end

class SharedFilesViolationsTest < Minitest::Test
  TEMPLATE = <<~MD
    ---
    applyTo: "**/package.json,**/*.gradle.kts"
    ---

    # Reviewing dependency updates
  MD
  TARGET = SharedFiles::TARGET
  DEPENDABOT = <<~YAML
    version: 2
    updates:
      - package-ecosystem: github-actions
        directory: "/"
        schedule:
          interval: daily
  YAML

  def violations(files)
    SharedFiles.violations(files, template: TEMPLATE).map(&:message)
  end

  def test_every_repository_needs_the_managed_file_byte_for_byte
    cases = {
      "identical" => [{ ".github/dependabot.yml" => DEPENDABOT, TARGET => TEMPLATE }, []],
      "changed" => [{ TARGET => TEMPLATE.sub("# Reviewing", "# Old") }, ["`#{TARGET}` avviker fra malen."]],
      "trailing newline" => [{ TARGET => TEMPLATE + "\n" }, ["`#{TARGET}` avviker fra malen."]],
      "missing" => [{ ".github/dependabot.yaml" => DEPENDABOT }, ["`#{TARGET}` mangler."]],
      "missing without dependabot" => [{}, ["`#{TARGET}` mangler."]],
    }
    cases.each { |name, (files, expected)| assert_equal expected, violations(files), name }
  end

  def test_biome_must_keep_its_formatter_away_from_markdown
    unsafe = "`biome.json`: `files.includes` mangler `!**/*.md`, så Biome kan ødelegge globber i Markdown-frontmatter."
    cases = {
      "everything" => ['{ "files": { "includes": ["**", "!node_modules"] } }', [unsafe]],
      "no includes" => ['{ "formatter": { "enabled": true } }', [unsafe]],
      "files is not an object" => ['{ "files": [], "markdown": true }', [unsafe]],
      "not an object" => ["[]", [unsafe]],
      "not json" => ["{ files", ["`biome.json` kan ikke leses som JSON."]],
      "excludes markdown" => ['{ "files": { "includes": ["**", "!**/*.md"] } }', []],
      "force-excludes markdown" => ['{ "files": { "includes": ["**", "!!**/*.md"] } }', []],
      "markdown formatter off" => ['{ "markdown": { "formatter": { "enabled": false } } }', []],
      "jsonc" => [%({\n  // Biome\n  "x": "a,}",\n  "files": { "includes": ["**", "!**/*.md",] }, /* end */\n}), []],
    }
    cases.each do |name, (biome, expected)|
      assert_equal expected, violations("biome.json" => biome, TARGET => TEMPLATE), name
    end
  end

  def test_npm_updates_must_ignore_major_updates_of_types_node
    npm = lambda do |ignore|
      update = { "package-ecosystem" => "npm", "directory" => "/", "schedule" => { "interval" => "daily" } }
      update["ignore"] = ignore if ignore
      { "version" => 2, "updates" => [update] }.to_yaml
    end
    missing = "`.github/dependabot.yml`: npm-oppdateringen for `/` ignorerer ikke major-versjoner av `@types/node`."
    major = { "dependency-name" => "@types/node", "update-types" => ["version-update:semver-major"] }
    cases = {
      "no ignore" => [npm.call(nil), [missing]],
      "other ignore" => [npm.call([{ "dependency-name" => "react" }]), [missing]],
      "minor only" => [npm.call([major.merge("update-types" => ["version-update:semver-minor"])]), [missing]],
      "major" => [npm.call([major]), []],
      "every version" => [npm.call([{ "dependency-name" => "@types/node" }]), []],
      "wildcard" => [npm.call([major.merge("dependency-name" => "@types/*")]), []],
      "not npm" => [DEPENDABOT, []],
    }
    cases.each do |name, (dependabot, expected)|
      files = { ".github/dependabot.yml" => dependabot, TARGET => TEMPLATE }
      assert_equal expected, violations(files), name
    end
  end

  def test_instructions_need_apply_to_globs_that_biome_has_not_rewritten
    path = ".github/instructions/kotlin.instructions.md"
    file = ->(front) { "---\n#{front}---\n\n# Kotlin\n" }
    invalid = ->(globs) { ["`#{path}`: ugyldige globber i `applyTo`: #{globs}."] }
    cases = {
      "valid" => [file.call(%(applyTo: "**/*.kt,src/**/*.{ts,tsx}"\n)), []],
      "rewritten by biome" => [file.call(%(applyTo: "**/*.kt,**/_.gradle.kts"\n)), invalid.call("`**/_.gradle.kts`")],
      "escaped" => [file.call(%(applyTo: "**/\\\\*.kt"\n)), invalid.call("`**/\\*.kt`")],
      "trailing comma" => [file.call(%(applyTo: "**/*.kt,"\n)), invalid.call("(tom)")],
      "only commas" => [file.call(%(applyTo: ",,"\n)), invalid.call("(tom)")],
      "missing" => [file.call(%(excludeAgent: "cloud-agent"\n)), ["`#{path}` mangler `applyTo`."]],
      "no front matter" => ["# Kotlin\n", ["`#{path}` mangler `applyTo`."]],
    }
    cases.each do |name, (content, expected)|
      assert_equal expected, violations(path => content, TARGET => TEMPLATE), name
    end
  end
end

class SharedFilesCheckTest < Minitest::Test
  TEMPLATE = "---\napplyTo: \"**/package.json\"\n---\n"

  def test_only_public_repositories_show_details
    files = {
      SharedFiles::TARGET => TEMPLATE,
      ".github/instructions/hemmelig.instructions.md" => "---\napplyTo: \"**/_.hemmelig\"\n---\n",
      ".github/dependabot.yml" => "updates:\n  - package-ecosystem: npm\n    directory: /hemmelig\n",
    }
    github = FakeGitHub.new(repository_responses("open", files).merge(repository_responses("closed", files, visibility: "internal")))

    out, = capture_io { assert_equal 1, SharedFiles.check(github, %w[open closed], template: TEMPLATE) }

    open_part, closed_part = out.split("- ❌ closed")
    assert_includes open_part, "`**/_.hemmelig`"
    assert_includes open_part, "`/hemmelig`"
    refute_includes closed_part, "hemmelig"
    assert_includes closed_part, "regel `apply-to`"
    assert_includes closed_part, "regel `dependabot-types-node`"
  end
end

class SharedFilesRolloutTest < Minitest::Test
  TEMPLATE = "---\napplyTo: \"**/package.json\"\n---\n\n# New\n"
  REPO = "/repos/navikt/example"
  TARGET = SharedFiles::TARGET
  BRANCH = SharedFiles::ROLLOUT_BRANCH
  APP = "teamesyfo-automerge[bot]"
  PULLS = "#{REPO}/pulls?state=open&head=navikt:shared-files%2Fdependency-updates-instructions"
  BRANCH_FILE = "#{REPO}/contents/#{TARGET}?ref=shared-files%2Fdependency-updates-instructions"

  def owned_compare(author: APP, files: [TARGET])
    { "ahead_by" => 1, "commits" => [{ "author" => { "login" => author } }],
      "files" => files.map { |file| { "filename" => file } } }
  end

  def repository(target_content, pull: nil, branch_content: nil, branch: nil, compare: owned_compare)
    files = { ".github/dependabot.yml" => "version: 2\nupdates: []\n" }
    files[TARGET] = target_content if target_content
    responses = repository_responses("example", files).merge(
      PULLS => pull ? [pull] : [],
      "#{REPO}/git/ref/heads/main" => { "object" => { "sha" => "abc123" } },
    )
    responses[BRANCH_FILE] = blob(branch_content).merge("sha" => "b1") if branch_content
    if branch
      responses["#{REPO}/git/ref/heads/#{BRANCH}"] = { "object" => { "sha" => branch } }
      responses["#{REPO}/compare/abc123...#{branch}"] = compare
    end
    responses["#{REPO}/compare/main...#{pull.dig('head', 'sha')}"] = compare if pull
    FakeGitHub.new(responses)
  end

  def pull(user: APP)
    { "number" => 7, "user" => { "login" => user }, "base" => { "ref" => "main" },
      "head" => { "sha" => "p1", "repo" => { "full_name" => "navikt/example" } } }
  end

  def rollout(github, apply: true)
    SharedFiles::Rollout.new(github, template: TEMPLATE, source: "navikt/x@deadbeef", app_login: APP)
                        .run("example", apply: apply)
  end

  def test_an_up_to_date_repository_gets_no_pull_request
    github = repository(TEMPLATE)
    assert_equal "à jour", rollout(github)
    assert_empty github.writes
  end

  def test_an_outdated_repository_gets_a_pull_request_with_the_template
    github = repository("# Old\n")
    assert_equal "åpnet PR", rollout(github)

    methods_and_paths = github.writes.map { |method, path, _| [method, path] }
    assert_equal [
      ["POST", "#{REPO}/git/refs"],
      ["PUT", "#{REPO}/contents/#{TARGET}"],
      ["POST", "#{REPO}/pulls"],
    ], methods_and_paths
    ref, file, pull = github.writes.map(&:last)
    assert_equal({ "ref" => "refs/heads/#{BRANCH}", "sha" => "abc123" }, ref)
    assert_equal TEMPLATE, file.fetch("content").unpack1("m")
    assert_equal BRANCH, file.fetch("branch")
    assert_equal({ "head" => BRANCH, "base" => "main" }, pull.slice("head", "base"))
  end

  def test_a_dry_run_writes_nothing
    github = repository("# Old\n")
    assert_equal "ville åpnet PR", rollout(github, apply: false)
    assert_empty github.writes
  end

  def test_an_open_pull_request_with_the_template_is_left_alone
    github = repository("# Old\n", pull: pull, branch_content: TEMPLATE)
    assert_equal "PR #7 er allerede à jour", rollout(github)
    assert_empty github.writes
  end

  def test_an_open_pull_request_with_an_older_template_gets_a_new_commit
    github = repository("# Old\n", pull: pull, branch_content: "# Older\n")
    assert_equal "oppdaterte PR #7", rollout(github)
    assert_equal [["PUT", "#{REPO}/contents/#{TARGET}"]], github.writes.map { |method, path, _| [method, path] }
    assert_equal "b1", github.writes.first.last.fetch("sha")
  end

  def test_a_branch_with_only_rollout_commits_is_reset
    github = repository("# Old\n", branch: "old1")
    assert_equal "åpnet PR", rollout(github)
    assert_equal ["PATCH", "#{REPO}/git/refs/heads/#{BRANCH}", { "sha" => "abc123", "force" => true }], github.writes.first
  end

  def test_changes_that_the_rollout_did_not_make_are_never_touched
    cases = {
      "pull request by someone else" => repository("# Old\n", pull: pull(user: "someone"), branch_content: "# Older\n"),
      "pull request with another commit" => repository("# Old\n", pull: pull, branch_content: "# Older\n",
                                                                 compare: owned_compare(author: "someone")),
      "branch with another file" => repository("# Old\n", branch: "old1", compare: owned_compare(files: [TARGET, "x"])),
      "branch with another commit" => repository("# Old\n", branch: "old1", compare: owned_compare(author: "someone")),
    }
    cases.each do |name, github|
      error = assert_raises(SharedFiles::Error, name) { rollout(github) }
      assert_match(/Rydd opp manuelt/, error.message, name)
      assert_empty github.writes, name
    end
  end
end
