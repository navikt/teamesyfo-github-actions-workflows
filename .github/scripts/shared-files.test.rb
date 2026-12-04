# frozen_string_literal: true

require "minitest/autorun"
require "tempfile"
require "uri"
require_relative "shared-files"

# Records writes and implements the create-only behavior of POST /git/refs.
class FakeGitHub
  attr_reader :writes, :responses, :reads
  attr_accessor :after_write, :before_write

  def initialize(responses)
    @responses = responses
    @writes = []
    @reads = []
  end

  def get(path)
    @reads << path
    @responses[path]
  end

  def write(method, path, body)
    @before_write&.call(method, path, body)
    @writes << [method, path, body]
    response = case [method, path.split("/").last]
               when ["POST", "trees"]
                 { "sha" => "new-tree" }
               when ["POST", "commits"]
                 { "sha" => "new-commit" }
               when ["POST", "refs"]
                 key = "#{path.delete_suffix('refs')}ref/#{body.fetch('ref').delete_prefix('refs/')}"
                 raise SharedFiles::Error, "GitHub POST: HTTP 422" if @responses[key]

                 @responses[key] = { "object" => { "sha" => body.fetch("sha") } }
               when ["POST", "pulls"]
                 repo = path.delete_suffix("/pulls")
                 { "number" => 17, "head" => { "sha" => @responses.fetch("#{repo}/git/ref/heads/#{body.fetch('head')}").dig("object", "sha") },
                   "base" => { "ref" => body.fetch("base"), "sha" => @responses.fetch("#{repo}/git/ref/heads/#{body.fetch('base')}").dig("object", "sha") } }
               when ["PATCH", "17"]
                 raise "unexpected PR mutation" unless body == { "state" => "closed" }
               else
                 raise "unexpected write to #{path}"
               end
    @after_write&.call(method, path, body)
    response
  end
end

def blob(content)
  { "content" => [content].pack("m"), "encoding" => "base64" }
end

# GET responses for a repository whose default branch main is at abc123 and
# has these files.
def repository_responses(name, files, visibility: "public")
  repo = "/repos/navikt/#{name}"
  responses = {
    repo => { "default_branch" => "main", "archived" => false, "visibility" => visibility,
              "private" => visibility == "private" },
    "#{repo}/git/ref/heads/main" => { "object" => { "sha" => "abc123" } },
    "#{repo}/git/trees/abc123?recursive=1" => {
      "tree" => files.keys.each_with_index.map do |path, i|
        { "path" => path, "type" => "blob", "mode" => "100644", "sha" => "#{name}-#{i}" }
      end,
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
      "comment joins tokens" => ['{ "markdown": { "formatter": { "enabled": fa/* */lse } } }', ["`biome.json` kan ikke leses som JSON."]],
      "comma without value" => ['{ "x": [,], "files": { "includes": ["!**/*.md"] } }', ["`biome.json` kan ikke leses som JSON."]],
      "unterminated comment" => ['{ "files": { "includes": ["!**/*.md"] } } /* end', ["`biome.json` kan ikke leses som JSON."]],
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
      "blank update-types" => [npm.call([major.merge("update-types" => nil)]), [missing]],
      "versions only" => [npm.call([{ "dependency-name" => "@types/node", "versions" => [">= 25"] }]), [missing]],
      "versions only, then major" => [npm.call([{ "dependency-name" => "@types/node", "versions" => [">= 25"] }, major]), []],
      "valid and malformed" => [npm.call([major, major.merge("update-types" => "version-update:semver-major")]), [missing]],
      "major as a string" => [npm.call([major.merge("update-types" => "version-update:semver-major")]), [missing]],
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
      "braces" => [file.call(%(applyTo: "src/{a,b/{c,d}}/*.kt"\n)), []],
      "rewritten inside braces" => [file.call(%(applyTo: "**/*.kt,src/{_.ts,*.tsx}"\n)), invalid.call("`src/{_.ts,*.tsx}`")],
      "blank alternative" => [file.call(%(applyTo: "{ ,**/*.kt}"\n)), invalid.call("`{ ,**/*.kt}`")],
      "too many alternatives" => [file.call(%(applyTo: "#{'{a,b}' * 11}"\n)), invalid.call("`#{'{a,b}' * 11}`")],
      "deeply nested braces" => [file.call(%(applyTo: "#{'{' * 30}a#{'}' * 30}"\n)), invalid.call("`#{'{' * 30}a#{'}' * 30}`")],
      "unbalanced braces" => [file.call(%(applyTo: "src/{a,b"\n)), invalid.call("`src/{a,b`")],
      "escaped" => [file.call(%(applyTo: "**/\\\\*.kt"\n)), invalid.call("`**/\\u005c*.kt`")],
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

  def test_only_a_local_run_shows_details
    files = {
      SharedFiles::TARGET => TEMPLATE,
      ".github/instructions/hemmelig.instructions.md" => "---\napplyTo: \"**/_.hemmelig\"\n---\n",
      ".github/dependabot.yml" => "updates:\n  - package-ecosystem: npm\n    directory: /hemmelig\n",
    }
    github = FakeGitHub.new(repository_responses("open", files).merge(repository_responses("closed", files, visibility: "internal")))

    run = lambda do |actions|
      actions ? ENV["GITHUB_ACTIONS"] = "true" : ENV.delete("GITHUB_ACTIONS")
      capture_io { assert_equal 1, SharedFiles.check(github, %w[open closed], template: TEMPLATE) }.first
    ensure
      ENV.delete("GITHUB_ACTIONS")
    end
    local = run.call(false)
    actions = run.call(true)

    assert_includes local, "`**/_.hemmelig`"
    assert_includes local, "`/hemmelig`"
    refute_includes actions, "hemmelig"
    assert_includes actions, "regel `apply-to`"
    assert_includes actions, "regel `dependabot-types-node`"
  end

  def test_a_repository_that_cannot_be_checked_does_not_stop_the_others
    deep = { SharedFiles::TARGET => TEMPLATE,
             ".github/instructions/deep.instructions.md" => "---\napplyTo: \"#{'{' * 5000}a#{'}' * 5000}\"\n---\n" }
    github = FakeGitHub.new(repository_responses("deep", deep).merge(repository_responses("ok", { SharedFiles::TARGET => TEMPLATE })))
    out, = capture_io { assert_equal 1, SharedFiles.check(github, %w[deep ok], template: TEMPLATE) }
    assert_includes out, "- ❌ deep"
    assert_includes out, "- ✅ ok"
  end

  def test_an_archived_repository_in_the_manifest_fails_the_check
    github = FakeGitHub.new({ "/repos/navikt/old" => { "archived" => true } })
    out, = capture_io { assert_equal 1, SharedFiles.check(github, %w[old], template: TEMPLATE) }
    assert_includes out, "- ⚠️ old kunne ikke sjekkes: repoet er arkivert"
  end

  def test_values_from_a_repository_cannot_add_lines_to_the_report
    files = {
      SharedFiles::TARGET => TEMPLATE,
      ".github/instructions/x\n- ✅ fake`.instructions.md" => "---\napplyTo: \"**/_.x\"\n---\n",
    }
    github = FakeGitHub.new(repository_responses("open", files))
    Tempfile.create("summary") do |summary|
      ENV["GITHUB_STEP_SUMMARY"] = summary.path
      out, = capture_io { SharedFiles.check(github, %w[open], template: TEMPLATE, details: true) }
      [out, File.read(summary.path)].each do |text|
        refute_includes text.lines.map(&:strip), "- ✅ fake`.instructions.md`: ugyldige globber i `applyTo`: `**/_.x`."
        assert_includes text, "`.github/instructions/x\\u000a- ✅ fake\\u0060.instructions.md`"
      end
    ensure
      ENV.delete("GITHUB_STEP_SUMMARY")
    end
  end

  def test_only_omitted_or_empty_selections_mean_all_repositories
    all = SharedFiles.repositories
    assert_equal all, SharedFiles.select_repositories(nil)
    assert_equal all, SharedFiles.select_repositories("")
    assert_raises(SharedFiles::Error) { SharedFiles.select_repositories(" ") }
    assert_equal %w[lumi], SharedFiles.select_repositories(" lumi, ")
    assert_raises(SharedFiles::Error) { SharedFiles.select_repositories(" , ") }
    assert_raises(SharedFiles::Error) { SharedFiles.select_repositories("lumi,ukjent") }
  end

  def test_rate_limits_stop_the_batch_and_hide_the_response_body
    github = FakeGitHub.new({})
    def github.get(_path)
      raise SharedFiles::StopRun, "GitHubs API-grense er nådd"
    end
    out, = capture_io { assert_equal 1, SharedFiles.check(github, %w[first later]) }
    assert_includes out, "Sjekken er stoppet"
    refute_includes out, "later"

    response = Net::HTTPForbidden.new("1.1", "403", "Forbidden")
    response["x-ratelimit-remaining"] = "0"
    http = Object.new
    http.define_singleton_method(:request) { |_| response }
    assert_raises(SharedFiles::StopRun) { SharedFiles::GitHub.new("token", http: http).get("/repos/closed") }
  end

  def test_http_errors_do_not_show_the_request_path
    http = Object.new
    def http.request(_req)
      Struct.new(:code, :body).new("500", "")
    end
    github = SharedFiles::GitHub.new("token", http: http)
    error = assert_raises(SharedFiles::Error) { github.get("/repos/navikt/closed/git/trees/hemmelig") }
    assert_equal "GitHub GET: HTTP 500", error.message
  end
end

class SharedFilesRolloutTest < Minitest::Test
  TEMPLATE = "---\napplyTo: \"**/package.json\"\n---\n\n# New\n"
  REPO = "/repos/navikt/example"
  SOURCE = "/repos/#{SharedFiles::SELF}"
  TARGET = SharedFiles::TARGET
  BRANCH = SharedFiles::ROLLOUT_BRANCH
  REF = "#{REPO}/git/ref/heads/#{BRANCH}"
  PULLS = "#{REPO}/pulls?state=open&head=navikt:shared-files%2Fdependency-updates-instructions"

  def setup
    @file = { "filename" => TARGET, "status" => "modified",
              "sha" => Digest::SHA1.hexdigest("blob #{TEMPLATE.bytesize}\0#{TEMPLATE}") }
    @source = FakeGitHub.new({
      "#{SOURCE}/commits?per_page=1" => [{ "sha" => "current" }],
      "#{SOURCE}/contents/#{SharedFiles::TEMPLATE}?ref=current" => blob(TEMPLATE),
      "#{SOURCE}/contents/#{SharedFiles::MANIFEST}?ref=current" => blob(File.read(File.join(SharedFiles::ROOT, SharedFiles::MANIFEST))),
    })
  end

  def repository(content = nil)
    files = { "biome.json" => "{}" }
    files[TARGET] = content if content
    FakeGitHub.new(repository_responses("example", files).merge(
      PULLS => [],
      "#{REPO}/git/commits/abc123" => { "tree" => { "sha" => "parent-tree" } },
      "#{REPO}/compare/abc123...new-commit" => { "files" => [@file] },
    ))
  end

  def rollout(github, apply: true)
    SharedFiles::Rollout.new(github, template: TEMPLATE, source_github: @source).run("example", apply: apply)
  end

  def with_pull(github)
    github.responses[PULLS] = [{ "head" => { "sha" => "pull-head", "repo" => { "full_name" => "navikt/example" } },
                                 "base" => { "ref" => "main" } }]
    github.responses["#{REPO}/compare/abc123...pull-head"] = { "files" => [@file] }
    github
  end

  def test_checked_in_template_and_its_copy
    actual = SharedFiles.template
    assert_empty SharedFiles.apply_to_violations(SharedFiles::TEMPLATE, actual)
    assert_equal actual, File.read(File.join(SharedFiles::ROOT, TARGET))
  end

  def test_rejects_an_invalid_source_template_before_reading_repositories
    github = repository
    assert_raises(SharedFiles::Error) do
      SharedFiles::Rollout.new(github, template: TEMPLATE.sub("package.json", "_.json"), source_github: @source)
    end
    assert_empty github.reads
    assert_empty github.writes
  end

  def test_current_file_and_dry_run_make_no_writes
    current = repository(TEMPLATE)
    assert_equal "à jour", rollout(current)
    assert_empty current.writes
    dry = repository
    assert_equal "ville åpnet PR", rollout(dry, apply: false)
    assert_empty dry.writes
    assert_empty @source.reads
  end

  def test_new_branch_and_pr_use_the_checked_file_and_revisions
    github = repository("older")
    github.responses.fetch("#{REPO}/git/trees/abc123?recursive=1")["tree"].last["mode"] = "100755"
    assert_equal "åpnet PR", rollout(github)
    assert_equal [["POST", "#{REPO}/git/trees"], ["POST", "#{REPO}/git/commits"], ["POST", "#{REPO}/git/refs"], ["POST", "#{REPO}/pulls"]],
                 github.writes.map { |method, path, _| [method, path] }
    tree, commit, ref, pull = github.writes.map(&:last)
    assert_equal({ "base_tree" => "parent-tree", "tree" => [{ "path" => TARGET, "mode" => "100755", "type" => "blob", "content" => TEMPLATE }] }, tree)
    assert_equal ["abc123"], commit.fetch("parents")
    assert_equal({ "ref" => "refs/heads/#{BRANCH}", "sha" => "new-commit" }, ref)
    assert_equal({ "head" => BRANCH, "base" => "main" }, pull.slice("head", "base"))
    assert_includes pull.fetch("body"), "/blob/current/#{SharedFiles::TEMPLATE}"
    refute_includes github.reads, "#{REPO}/git/blobs/example-0" # unrelated biome.json
  end

  def test_rerunning_an_obsolete_source_or_manifest_makes_no_writes
    [SharedFiles::TEMPLATE, SharedFiles::MANIFEST].each do |path|
      key = "#{SOURCE}/contents/#{path}?ref=current"
      original = @source.responses[key]
      @source.responses[key] = blob("changed on main")
      github = repository
      assert_raises(SharedFiles::StopRun) { rollout(github) }
      assert_empty github.writes
      @source.responses[key] = original
    end
  end

  def test_stale_source_stops_the_batch
    github = repository
    @source.responses["#{SOURCE}/contents/#{SharedFiles::TEMPLATE}?ref=current"] = blob("changed")
    out, = capture_io { assert_equal 1, SharedFiles.rollout(github, %w[example later], apply: true, source_github: @source) }
    assert_includes out, "Utrullingen er stoppet"
    refute_includes github.reads, "/repos/navikt/later"
    assert_empty github.writes
  end

  def test_existing_proposal_is_reported_without_modification
    github = with_pull(repository("old"))
    assert_match(/åpen PR foreslår gjeldende mal/, rollout(github))
    assert_empty github.writes
    github.responses["#{REPO}/compare/abc123...pull-head"]["files"].first["sha"] = "older"
    assert_match(/krever gjennomgang/, assert_raises(SharedFiles::Error) { rollout(github) }.message)
    assert_empty github.writes
  end

  def test_rollback_with_an_old_pr_requires_manual_review
    github = with_pull(repository(TEMPLATE))
    assert_match(/bør lukkes/, assert_raises(SharedFiles::Error) { rollout(github) }.message)
    assert_empty github.writes
  end

  def test_proposals_with_other_changes_another_base_or_multiple_prs_require_review
    [->(g) { g.responses[PULLS].first["base"]["ref"] = "other" },
     ->(g) { g.responses[PULLS] << g.responses[PULLS].first },
     ->(g) { g.responses["#{REPO}/compare/abc123...pull-head"]["files"] << { "filename" => "other" } }].each do |change|
      github = with_pull(repository)
      change.call(github)
      assert_match(/krever gjennomgang/, assert_raises(SharedFiles::Error) { rollout(github) }.message)
      assert_empty github.writes
    end
  end

  def test_leftover_branch_is_never_reused
    github = repository
    github.responses[REF] = { "object" => { "sha" => "old" } }
    assert_match(/uten åpen PR/, assert_raises(SharedFiles::Error) { rollout(github) }.message)
    assert_empty github.writes
  end

  def test_another_creator_wins_the_race_to_create_a_branch
    github = repository
    github.before_write = lambda do |_, path, _|
      github.responses[REF] = { "object" => { "sha" => "other" } } if path.end_with?("/git/refs")
    end
    assert_raises(SharedFiles::Error) { rollout(github) }
    assert_equal "other", github.responses[REF].dig("object", "sha")
    refute github.writes.any? { |_, path, _| path.end_with?("/pulls") }
  end

  def test_a_commit_with_another_change_is_never_published
    [[@file, { "filename" => "other" }], [@file.merge("status" => "renamed")], [@file.merge("sha" => "wrong")]].each do |files|
      github = repository
      github.responses["#{REPO}/compare/abc123...new-commit"] = { "files" => files }
      assert_raises(SharedFiles::Error) { rollout(github) }
      refute github.responses.key?(REF)
    end
  end

  def test_unsafe_paths_or_an_unreadable_pr_list_stop_the_rollout
    %w[040000 120000 160000].each do |mode|
      github = repository("older")
      github.responses.fetch("#{REPO}/git/trees/abc123?recursive=1")["tree"].last["mode"] = mode
      assert_raises(SharedFiles::Error) { rollout(github) }
      assert_empty github.writes
    end
    github = repository
    github.responses.fetch("#{REPO}/git/trees/abc123?recursive=1")["tree"] << { "path" => ".github/instructions", "type" => "blob", "mode" => "120000" }
    assert_raises(SharedFiles::Error) { rollout(github, apply: false) }
    assert_empty github.writes

    github = repository
    github.responses.delete(PULLS)
    assert_raises(SharedFiles::Error) { rollout(github) }
    assert_empty github.writes
  end

  def test_branch_or_pr_changes_before_opening_leave_the_branch_for_inspection
    [->(g) { g.responses[REF]["object"]["sha"] = "other" },
     ->(g) { with_pull(g) },
     ->(g) { g.responses[REPO]["default_branch"] = "trunk" }].each do |change|
      github = repository
      github.after_write = ->(_, path, _) { change.call(github) if path.end_with?("/git/refs") }
      assert_raises(SharedFiles::Error) { rollout(github) }
      refute github.writes.any? { |_, path, _| path.end_with?("/pulls") }
    end
  end

  def test_failure_to_close_a_new_pr_requests_manual_cleanup
    github = repository
    github.before_write = lambda do |method, path, _|
      github.responses[REF]["object"]["sha"] = "changed" if path == "#{REPO}/pulls"
      raise SharedFiles::Error, "GitHub PATCH: HTTP 403" if method == "PATCH"
    end
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/lukk den manuelt/, error.message)
  end

  def test_a_concurrent_fast_forward_is_safe_only_while_the_target_and_pr_diff_still_match
    cases = [
      [nil, nil, "abc123", [@file], true],
      ["old", {}, "abc123", [@file], true],
      ["old", { "sha" => "local-change" }, "abc123", [@file], false],
      ["old", { "mode" => "100755" }, "abc123", [@file], false],
      [nil, {}, "abc123", [@file], false],
      ["old", nil, "abc123", [@file], false],
      ["old", {}, "older-ancestor", [@file], false],
      ["old", {}, "abc123", [@file, { "filename" => "extra" }], false],
    ]
    cases.each do |previous, change, ancestor, diff, safe|
      github = repository(previous)
      github.before_write = lambda do |_, path, _|
        github.responses["#{REPO}/git/ref/heads/main"]["object"]["sha"] = "advanced" if path == "#{REPO}/pulls"
      end
      target = { "path" => TARGET, "type" => "blob", "mode" => "100644", "sha" => "example-1" }
      github.responses["#{REPO}/git/trees/advanced?recursive=1"] = { "tree" => change ? [target.merge(change)] : [] }
      github.responses["#{REPO}/compare/advanced...new-commit"] = { "merge_base_commit" => { "sha" => ancestor }, "files" => diff }
      if safe
        assert_equal "åpnet PR", rollout(github)
        refute github.writes.any? { |method, _, _| method == "PATCH" }
      else
        assert_raises(SharedFiles::Error) { rollout(github) }
        assert_equal ["PATCH", "#{REPO}/pulls/17", { "state" => "closed" }], github.writes.last
      end
    end
  end

  def test_only_the_just_created_pr_is_closed_when_its_revisions_change
    [REF, "#{REPO}/git/ref/heads/main"].each do |ref|
      github = repository
      github.before_write = ->(_, path, _) { github.responses[ref]["object"]["sha"] = "other" if path == "#{REPO}/pulls" }
      assert_match(/PR-en er lukket/, assert_raises(SharedFiles::Error) { rollout(github) }.message)
      assert_equal [["PATCH", "#{REPO}/pulls/17", { "state" => "closed" }]], github.writes.select { |method, _, _| method == "PATCH" }
    end
  end
end
