# frozen_string_literal: true

require "minitest/autorun"
require "tempfile"
require "uri"
require_relative "shared-files"

# Answers GET requests from a fixed map and records every write. Like
# GitHub, it rejects a ref update without force unless the new commit
# descends from the current tip of the branch. ancestors maps a commit to its
# older ancestors.
class FakeGitHub
  attr_reader :writes, :refs, :responses

  # author is the login that pull requests created through the fake get.
  def initialize(responses, refs: {}, ancestors: {}, author: nil)
    @author = author
    @responses = responses
    @refs = refs
    @ancestors = ancestors
    @parents = {}
    @changed = {}
    @writes = []
  end

  def after_get(&block)
    @after_get = block
  end

  def after_write(&block)
    @after_write = block
  end

  # The block decides which writes fail, as GitHub would with an error.
  def fail_write(&block)
    @fail_write = block
  end

  # A comparison with a commit that the fake created lists the paths that its
  # tree write changed, unless the test gave another response.
  def get(path)
    created = path[%r{/compare/[^.]+\.\.\.(new\d+)\z}, 1]
    generated = created && { "ahead_by" => 1, "files" => @changed[created].map { |file| { "filename" => file } } }
    branch = path[%r{/git/ref/heads/(.+)\z}, 1]
    response = if branch && @refs.key?(branch)
                 @refs[branch] && { "object" => { "sha" => @refs[branch] } }
               else
                 @responses.fetch(path) { generated }
               end
    @after_get&.call(path)
    response.is_a?(Array) ? response.map { |item| with_current_head(item) } : response
  end

  # A pull request's head is the current tip of its branch.
  def with_current_head(item)
    ref = item.is_a?(Hash) && item.dig("head", "ref")
    return item unless ref && @refs.key?(ref)

    item.merge("head" => item["head"].merge("sha" => @refs[ref]))
  end

  def write(method, path, body)
    raise SharedFiles::Error, "GitHub #{method}: HTTP 500" if @fail_write&.call(method, path)

    response = { "sha" => "new#{@writes.length + 1}" }
    @changed[response["sha"]] = body["tree"].map { |entry| entry["path"] } if path.end_with?("/git/trees")
    if path.end_with?("/git/commits")
      @parents[response["sha"]] = body["parents"]
      @changed[response["sha"]] = @changed[body["tree"]]
    end
    if path.end_with?("/git/refs")
      branch = body["ref"].delete_prefix("refs/heads/")
      raise SharedFiles::Error, "GitHub POST: HTTP 422" if @refs[branch]

      @refs[branch] = body["sha"]
    elsif path.include?("/git/refs/heads/")
      branch = path.split("/git/refs/heads/").last
      parent = Array(@parents[body["sha"]]).first
      fast_forward = [parent, *@ancestors[parent]].include?(@refs[branch])
      raise SharedFiles::Error, "GitHub PATCH: HTTP 422" unless body["force"] || fast_forward

      @refs[branch] = body["sha"]
    elsif path.end_with?("/pulls")
      response = { "number" => 9, "user" => { "login" => @author }, "base" => { "ref" => body["base"] },
                   "head" => { "ref" => body["head"], "sha" => @refs[body["head"]],
                               "repo" => { "full_name" => path[%r{/repos/([^/]+/[^/]+)/}, 1] } } }
      list = "#{path}?state=open&head=navikt:#{URI.encode_www_form_component(body['head'])}"
      @responses[list] = Array(@responses[list]) + [response]
    end
    @writes << [method, path, body]
    @after_write&.call(method, path)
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
    github = FakeGitHub.new(repository_responses("deep", deep).merge(repository_responses("ok", SharedFiles::TARGET => TEMPLATE)))
    out, = capture_io { assert_equal 1, SharedFiles.check(github, %w[deep ok], template: TEMPLATE) }
    assert_includes out, "- ❌ deep"
    assert_includes out, "- ✅ ok"
  end

  def test_an_archived_repository_in_the_manifest_fails_the_check
    github = FakeGitHub.new("/repos/navikt/old" => { "archived" => true })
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

  def test_a_selection_without_names_is_rejected_unless_it_is_blank
    all = SharedFiles.repositories
    assert_equal all, SharedFiles.select_repositories(nil)
    assert_equal all, SharedFiles.select_repositories(" ")
    assert_equal %w[lumi], SharedFiles.select_repositories(" lumi, ")
    assert_raises(SharedFiles::Error) { SharedFiles.select_repositories(" , ") }
    assert_raises(SharedFiles::Error) { SharedFiles.select_repositories("lumi,ukjent") }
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
  TARGET = SharedFiles::TARGET
  BRANCH = SharedFiles::ROLLOUT_BRANCH
  APP = "teamesyfo-automerge[bot]"
  PULLS = "#{REPO}/pulls?state=open&head=navikt:shared-files%2Fdependency-updates-instructions"

  def compare(files: [TARGET], ahead_by: 1)
    { "ahead_by" => ahead_by, "files" => files.map { |file| file.is_a?(Hash) ? file : { "filename" => file } } }
  end

  # A repository whose default branch main is at abc123. pull is an open pull
  # request from the rollout branch at p1, branch a leftover rollout branch.
  def repository(target_content, pull: nil, pull_content: nil, pull_mode: "100644", branch: nil, compare: self.compare)
    files = { ".github/dependabot.yml" => "version: 2\nupdates: []\n" }
    files[TARGET] = target_content if target_content
    responses = repository_responses("example", files).merge(
      PULLS => pull ? [pull] : [],
      "#{REPO}/git/commits/abc123" => { "tree" => { "sha" => "tree-abc123" } },
      "#{REPO}/git/commits/p1" => { "tree" => { "sha" => "tree-p1" } },
    )
    if pull_content
      responses["#{REPO}/git/trees/p1?recursive=1"] =
        { "tree" => [{ "path" => TARGET, "type" => "blob", "mode" => pull_mode, "sha" => "p1-target" }] }
      responses["#{REPO}/git/blobs/p1-target"] = blob(pull_content)
    end
    if pull
      responses["#{REPO}/compare/main...p1"] = compare
    end
    if branch
      responses["#{REPO}/git/ref/heads/#{BRANCH}"] = { "object" => { "sha" => branch } }
      responses["#{REPO}/compare/abc123...#{branch}"] = compare
    end
    ancestors = branch && compare["ahead_by"] == 0 ? { "abc123" => [branch] } : {}
    FakeGitHub.new(responses, refs: { BRANCH => pull ? "p1" : branch }, ancestors: ancestors, author: APP)
  end

  def pull(user: APP, number: 7, base: "main")
    { "number" => number, "user" => { "login" => user }, "base" => { "ref" => base },
      "head" => { "ref" => BRANCH, "sha" => "p1", "repo" => { "full_name" => "navikt/example" } } }
  end

  def rollout(github, apply: true)
    SharedFiles::Rollout.new(github, template: TEMPLATE, source: "navikt/x@deadbeef", app_login: APP)
                        .run("example", apply: apply)
  end

  def calls(github)
    github.writes.map { |method, path, _| [method, path.delete_prefix(REPO)] }
  end

  def test_an_up_to_date_repository_gets_no_pull_request
    github = repository(TEMPLATE)
    assert_equal "à jour", rollout(github)
    assert_empty github.writes
  end

  def test_an_outdated_repository_gets_a_pull_request_with_only_the_template
    github = repository("# Old\n")
    assert_equal "åpnet PR", rollout(github)

    assert_equal [%w[POST /git/trees], %w[POST /git/commits], %w[POST /git/refs], %w[POST /pulls]], calls(github)
    tree, commit, ref, pull = github.writes.map(&:last)
    assert_equal({ "base_tree" => "tree-abc123",
                   "tree" => [{ "path" => TARGET, "mode" => "100644", "type" => "blob", "content" => TEMPLATE }] }, tree)
    assert_equal ["abc123"], commit.fetch("parents")
    assert_equal({ "ref" => "refs/heads/#{BRANCH}", "sha" => "new2" }, ref)
    assert_equal({ "head" => BRANCH, "base" => "main" }, pull.slice("head", "base"))
  end

  def test_a_dry_run_writes_nothing
    github = repository("# Old\n")
    assert_equal "ville åpnet PR", rollout(github, apply: false)
    assert_empty github.writes
  end

  def test_an_open_pull_request_with_the_template_is_left_alone
    github = repository("# Old\n", pull: pull, pull_content: TEMPLATE)
    assert_equal "PR-en er allerede à jour", rollout(github)
    assert_empty github.writes
  end

  def test_an_open_pull_request_with_an_older_template_gets_a_commit_on_its_tip
    github = repository("# Old\n", pull: pull, pull_content: "# Older\n")
    assert_equal "oppdaterte PR-en", rollout(github)
    assert_equal [%w[POST /git/trees], %w[POST /git/commits], ["PATCH", "/git/refs/heads/#{BRANCH}"]], calls(github)
    assert_equal "new2", github.refs[BRANCH]
  end

  def test_a_leftover_branch_that_main_contains_moves_forward
    github = repository("# Old\n", branch: "old1", compare: compare(ahead_by: 0))
    assert_equal "åpnet PR", rollout(github)
    assert_equal ["PATCH", "/git/refs/heads/#{BRANCH}"], calls(github)[2]
    assert_equal false, github.writes[2].last.fetch("force")
  end

  def test_a_push_after_the_check_stops_the_update
    github = repository("# Old\n", pull: pull, pull_content: "# Older\n")
    github.after_get { |path| github.refs[BRANCH] = "p2" if path.end_with?("/compare/main...p1") }
    assert_raises(SharedFiles::Error) { rollout(github) }
    assert_equal "p2", github.refs[BRANCH]
    refute_includes calls(github).map(&:first), "PATCH"
  end

  # Pushes right after the last check before the pull request is opened.
  def push_before_opening(github)
    github.after_get { |path| github.refs[BRANCH] = "intruder" if path == PULLS && github.refs[BRANCH].to_s.start_with?("new") }
  end

  def test_a_push_before_the_pull_request_is_opened_closes_it
    github = repository("# Old\n")
    push_before_opening(github)
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/PR-en er lukket/, error.message)
    assert_equal ["PATCH", "#{REPO}/pulls/9", { "state" => "closed" }], github.writes.last
  end

  def test_a_pull_request_that_cannot_be_closed_is_reported
    github = repository("# Old\n")
    push_before_opening(github)
    github.fail_write { |method, path| method == "PATCH" && path.include?("/pulls/") }
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/kunne ikke lukkes/, error.message)
    refute_match(/9/, error.message)
  end

  def test_the_commit_is_built_on_the_checked_default_branch
    github = repository("# Old\n")
    github.after_get do |path|
      github.responses["#{REPO}/git/ref/heads/main"] = { "object" => { "sha" => "zzz" } } if path.include?("/git/trees/")
    end
    assert_equal "åpnet PR", rollout(github)
    assert_equal ["abc123"], github.writes[1].last.fetch("parents")
  end

  def test_a_managed_path_that_is_not_a_regular_file_is_never_replaced
    github = repository(nil)
    github.responses["#{REPO}/git/trees/abc123?recursive=1"]["tree"] << { "path" => "#{TARGET}/x", "type" => "blob", "mode" => "100644" }
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/ikke en vanlig fil/, error.message)
    assert_empty github.writes
  end

  def test_a_commit_that_changes_more_than_the_managed_file_is_never_used
    github = repository("# Old\n")
    github.responses["#{REPO}/compare/abc123...new2"] = compare(files: [TARGET, "x"])
    assert_raises(SharedFiles::Error) { rollout(github) }
    assert_equal [%w[POST /git/trees], %w[POST /git/commits]], calls(github)
  end

  def test_a_symlink_in_the_pull_request_is_never_replaced
    github = repository("# Old\n", pull: pull, pull_content: "# Older\n", pull_mode: "120000")
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/ikke en vanlig fil/, error.message)
    assert_empty github.writes
  end

  def test_pull_requests_that_change_before_the_update_stop_it
    github = repository("# Old\n", pull: pull, pull_content: "# Older\n")
    github.after_write { |_method, path| github.responses[PULLS] = [] if path.end_with?("/git/commits") }
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/branchen er ikke endret/, error.message)
    refute_includes calls(github).map(&:first), "PATCH"
  end

  def test_pull_requests_that_change_during_the_update_are_reported
    github = repository("# Old\n", pull: pull, pull_content: "# Older\n")
    github.after_write do |method, _path|
      github.responses[PULLS] = [pull, pull(user: "someone", number: 8)] if method == "PATCH"
    end
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/Sjekk branchen og PR-ene manuelt/, error.message)
  end

  def test_a_pull_request_opened_before_the_branch_is_written_stops_it
    github = repository("# Old\n")
    github.after_write { |_method, path| github.responses[PULLS] = [pull(user: "someone")] if path.end_with?("/git/commits") }
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/branchen er ikke endret/, error.message)
    assert_equal [%w[POST /git/trees], %w[POST /git/commits]], calls(github)
  end

  def test_another_pull_request_opened_with_the_new_one_is_reported
    github = repository("# Old\n")
    github.after_write do |_method, path|
      github.responses[PULLS] += [pull(number: 10)] if path.end_with?("/pulls")
    end
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/Sjekk branchen og PR-ene manuelt/, error.message)
  end

  def test_a_pull_request_whose_head_or_base_changes_after_the_update_is_reported
    cases = {
      "push after the update" => ->(github) { github.refs[BRANCH] = "intruder" },
      "new base" => ->(github) { github.responses[PULLS] = [pull(base: "other")] },
    }
    cases.each do |name, change|
      github = repository("# Old\n", pull: pull, pull_content: "# Older\n")
      github.after_write { |method, _path| change.call(github) if method == "PATCH" }
      error = assert_raises(SharedFiles::Error, name) { rollout(github) }
      assert_match(/Sjekk branchen og PR-ene manuelt/, error.message, name)
    end
  end

  def test_a_push_after_the_new_pull_request_is_opened_is_reported
    github = repository("# Old\n")
    github.after_write { |_method, path| github.refs[BRANCH] = "intruder" if path.end_with?("/pulls") }
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/Sjekk branchen og PR-ene manuelt/, error.message)
  end

  def test_changes_after_the_branch_is_written_stop_the_new_pull_request
    cases = {
      "reopened pull request" => ->(github) { github.responses[PULLS] = [pull(user: "someone", base: "other")] },
      "push" => ->(github) { github.refs[BRANCH] = "intruder" },
    }
    cases.each do |name, change|
      github = repository("# Old\n")
      github.after_write { |_method, path| change.call(github) if path.end_with?("/git/refs") }
      error = assert_raises(SharedFiles::Error, name) { rollout(github) }
      assert_match(/ingen PR er åpnet/, error.message, name)
      refute_includes calls(github), %w[POST /pulls], name
    end
  end

  def test_a_switch_of_the_default_branch_stops_the_rollout
    [repository("# Old\n"), repository("# Old\n", pull: pull, pull_content: "# Older\n")].each do |github|
      github.after_write { |_method, path| github.responses[REPO]["default_branch"] = "trunk" if path.end_with?("/git/commits") }
      error = assert_raises(SharedFiles::Error) { rollout(github) }
      assert_match(/default-branchen ble byttet/, error.message)
      assert_equal [%w[POST /git/trees], %w[POST /git/commits]], calls(github)
    end
  end

  def test_a_leftover_branch_that_changes_is_never_moved
    github = repository("# Old\n", branch: "old1", compare: compare(ahead_by: 0))
    github.after_write { |_method, path| github.refs[BRANCH] = "abc123" if path.end_with?("/git/commits") }
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/er ikke flyttet/, error.message)
    refute_includes calls(github).map(&:first), "PATCH"
  end

  def test_a_reset_of_the_default_branch_stops_the_rollout
    github = repository("# Old\n")
    github.after_write do |_method, path|
      github.responses["#{REPO}/compare/main...new2"] = compare(files: [TARGET, "x"]) if path.end_with?("/git/commits")
    end
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/mer enn/, error.message)
    assert_equal [%w[POST /git/trees], %w[POST /git/commits]], calls(github)
  end

  def test_a_default_branch_with_the_rollout_branch_name_is_never_written
    github = repository("# Old\n")
    github.responses[REPO]["default_branch"] = BRANCH
    github.refs[BRANCH] = "abc123"
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/default-branchen heter/, error.message)
    assert_empty github.writes
  end

  def test_a_push_during_the_final_check_is_reported
    github = repository("# Old\n", pull: pull, pull_content: "# Older\n")
    github.after_get do |path|
      github.refs[BRANCH] = "intruder" if path == "#{REPO}/compare/main...new2" && calls(github).map(&:first).include?("PATCH")
    end
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/Sjekk branchen og PR-ene manuelt/, error.message)
  end

  def test_a_branch_shared_by_several_pull_requests_is_never_changed
    github = repository("# Old\n", pull: pull, pull_content: "# Older\n")
    github.responses[PULLS] = [pull, pull(user: "someone", number: 8)]
    error = assert_raises(SharedFiles::Error) { rollout(github) }
    assert_match(/flere åpne PR-er/, error.message)
    assert_empty github.writes
  end

  def test_changes_that_the_rollout_did_not_make_are_never_touched
    cases = {
      "pull request by someone else" => repository("# Old\n", pull: pull(user: "someone"), pull_content: "# Older\n"),
      "pull request that changes another file" => repository("# Old\n", pull: pull, pull_content: "# Older\n",
                                                                       compare: compare(files: [TARGET, "x"])),
      "pull request that renames another file" =>
        repository("# Old\n", pull: pull, pull_content: "# Older\n",
                               compare: compare(files: [{ "filename" => TARGET, "previous_filename" => "x" }])),
      "leftover branch with its own commits" => repository("# Old\n", branch: "old1", compare: compare(ahead_by: 1)),
    }
    cases.each do |name, github|
      error = assert_raises(SharedFiles::Error, name) { rollout(github) }
      assert_match(/Rydd opp manuelt/, error.message, name)
      assert_empty github.writes, name
    end
  end
end
