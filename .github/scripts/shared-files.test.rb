# frozen_string_literal: true

require "minitest/autorun"
require_relative "shared-files"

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
    SharedFiles.violations(files, template: TEMPLATE)
  end

  def test_managed_file_must_equal_the_template_when_the_repository_uses_dependabot
    cases = {
      "identical" => [{ ".github/dependabot.yml" => DEPENDABOT, TARGET => TEMPLATE }, []],
      "changed" => [{ ".github/dependabot.yml" => DEPENDABOT, TARGET => TEMPLATE + "local rule\n" },
                    ["`#{TARGET}` avviker fra malen."]],
      "missing" => [{ ".github/dependabot.yaml" => DEPENDABOT }, ["`#{TARGET}` mangler."]],
      "missing without dependabot" => [{}, []],
      "changed without dependabot" => [{ TARGET => TEMPLATE.sub("# Reviewing", "# Old") }, ["`#{TARGET}` avviker fra malen."]],
    }
    cases.each { |name, (files, expected)| assert_equal expected, violations(files), name }
  end

  def test_biome_must_keep_its_formatter_away_from_markdown
    unsafe = "`biome.json`: `files.includes` mangler `!**/*.md`, så Biome kan ødelegge globber i Markdown-frontmatter."
    cases = {
      "everything" => ['{ "files": { "includes": ["**", "!node_modules"] } }', [unsafe]],
      "no includes" => ['{ "formatter": { "enabled": true } }', [unsafe]],
      "excludes markdown" => ['{ "files": { "includes": ["**", "!**/*.md"] } }', []],
      "force-excludes markdown" => ['{ "files": { "includes": ["**", "!!**/*.md"] } }', []],
      "markdown formatter off" => ['{ "markdown": { "formatter": { "enabled": false } } }', []],
      "jsonc" => [%({\n  // Biome\n  "files": { "includes": ["**", "!**/*.md",] }, /* end */\n}), []],
    }
    cases.each { |name, (biome, expected)| assert_equal expected, violations("biome.json" => biome), name }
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
    cases = {
      "valid" => [file.call(%(applyTo: "**/*.kt,src/**/*.{ts,tsx}"\n)), []],
      "rewritten by biome" => [file.call(%(applyTo: "**/*.kt,**/_.gradle.kts"\n)),
                               ["`#{path}`: ugyldige globber i `applyTo`: `**/_.gradle.kts`."]],
      "escaped" => [file.call(%(applyTo: "**/\\\\*.kt"\n)), ["`#{path}`: ugyldige globber i `applyTo`: `**/\\*.kt`."]],
      "missing" => [file.call(%(excludeAgent: "cloud-agent"\n)), ["`#{path}` mangler `applyTo`."]],
      "no front matter" => ["# Kotlin\n", ["`#{path}` mangler `applyTo`."]],
    }
    cases.each { |name, (content, expected)| assert_equal expected, violations(path => content), name }
  end
end

class SharedFilesRolloutTest < Minitest::Test
  TEMPLATE = "---\napplyTo: \"**/package.json\"\n---\n\n# New\n"
  REPO = "/repos/navikt/example"
  TARGET = SharedFiles::TARGET
  BRANCH = SharedFiles::ROLLOUT_BRANCH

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

  def repository(target_content, open_pulls: [], branch_content: nil)
    tree = [{ "path" => ".github/dependabot.yml", "type" => "blob", "sha" => "d1" }]
    tree << { "path" => TARGET, "type" => "blob", "sha" => "t1" } if target_content
    responses = {
      REPO => { "default_branch" => "main", "archived" => false },
      "#{REPO}/git/trees/main?recursive=1" => { "tree" => tree, "truncated" => false },
      "#{REPO}/git/blobs/d1" => blob("version: 2\nupdates: []\n"),
      "#{REPO}/git/blobs/t1" => blob(target_content.to_s),
      "#{REPO}/pulls?state=open&head=navikt:#{BRANCH}" => open_pulls,
      "#{REPO}/git/ref/heads/main" => { "object" => { "sha" => "abc123" } },
    }
    if branch_content
      responses["#{REPO}/contents/#{TARGET}?ref=#{BRANCH}"] =
        blob(branch_content).merge("sha" => "b1")
    end
    FakeGitHub.new(responses)
  end

  def rollout(github, apply: true)
    SharedFiles::Rollout.new(github, template: TEMPLATE, source: "navikt/x@deadbeef").run("example", apply: apply)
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
    github = repository("# Old\n", open_pulls: [{ "number" => 7 }], branch_content: TEMPLATE)
    assert_equal "PR #7 er allerede à jour", rollout(github)
    assert_empty github.writes
  end

  def test_an_open_pull_request_with_an_older_template_gets_a_new_commit
    github = repository("# Old\n", open_pulls: [{ "number" => 7 }], branch_content: "# Older\n")
    assert_equal "oppdaterte PR #7", rollout(github)
    assert_equal [["PUT", "#{REPO}/contents/#{TARGET}"]], github.writes.map { |method, path, _| [method, path] }
    assert_equal "b1", github.writes.first.last.fetch("sha")
  end
end
