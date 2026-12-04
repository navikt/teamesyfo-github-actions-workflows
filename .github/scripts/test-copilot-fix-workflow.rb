# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class LockfileWorkflowTest < Minitest::Test
  WORKFLOW = File.expand_path("../workflows/shared/dependabot-copilot-fix.md", __dir__)
  JOBS = YAML.safe_load(File.read(WORKFLOW).split(/^---\s*$/, 3).fetch(1)).fetch("jobs")
  APPLY = JOBS.fetch("package_guard").fetch("steps").find { |step| step["id"] == "apply" }.fetch("run")
  PUSH = JOBS.fetch("lockfile_push").fetch("steps").find { |step| step["id"] == "push" }.fetch("run")

  def setup
    @tmp = Dir.mktmpdir("lockfile-workflow")
    @repo = File.join(@tmp, "checkout")
    @remote = File.join(@tmp, "remote.git")
    @branch = "dependabot/npm_and_yarn/example-2"
    FileUtils.mkdir_p(@repo)
    @env = {
      "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1", "GIT_ALLOW_PROTOCOL" => "file",
      "RUNNER_TEMP" => @tmp, "GITHUB_OUTPUT" => File.join(@tmp, "outputs"),
      "GIT_TOKEN" => "fixture", "REPO" => "fixture/consumer", "HEAD_REF" => @branch,
      "LOCKFILE" => "package-lock.json",
    }
    git("init", "--quiet", "--bare", @remote)
    git("init", "--quiet")
    git("config", "user.name", "Fixture")
    git("config", "user.email", "fixture@example.invalid")
    git("config", "url.#{@remote}.insteadOf", "https://github.com/fixture/consumer.git")
    git("checkout", "-qb", @branch)
    write("package.json", '{"dependencies":{"example":"1.0.0"}}')
    write("package-lock.json", '{"lockfileVersion":3}')
    git("add", ".")
    git("commit", "-qm", "Initial dependency")
    @env["VALIDATED_SHA"] = git("rev-parse", "HEAD")
    write("package.json", '{"dependencies":{"example":"2.0.0"}}')
    git("commit", "-qam", "Update dependency")
    @env["PUSHED_SHA"] = git("rev-parse", "HEAD")
    @env["TREE"] = git("rev-parse", "HEAD^{tree}")
    git("push", "--quiet", @remote, "HEAD:refs/heads/#{@branch}")
    artifact = File.join(@tmp, "prepared-lockfile", @env.fetch("LOCKFILE"))
    FileUtils.mkdir_p(File.dirname(artifact))
    File.write(artifact, '{"lockfileVersion":3,"packages":{}}')
    @env["LOCK_BLOB"] = git("hash-object", "--no-filters", artifact)
  end

  def teardown
    FileUtils.remove_entry(@tmp)
  end

  def write(path, content)
    File.write(File.join(@repo, path), content)
  end

  def git(*args)
    out, status = Open3.capture2e(@env, "git", *args, chdir: @repo)
    assert status.success?, out
    out.strip
  end

  def run_step(script)
    File.write(@env.fetch("GITHUB_OUTPUT"), "")
    Open3.capture2e(@env, "bash", "-c", script, chdir: @repo)
  end

  def tip
    git("--git-dir=#{@remote}", "rev-parse", "refs/heads/#{@branch}")
  end

  def test_preparation_precedes_every_push
    guard = JOBS.fetch("package_guard")
    assert_equal({ "contents" => "read", "packages" => "read" }, guard.fetch("permissions"))
    assert_includes JOBS.fetch("head_guard").fetch("needs"), "package_guard"
    assert_includes JOBS.fetch("safe_outputs").fetch("if"), "needs.head_guard.result == 'success'"
    assert_equal({ "contents" => "write" }, JOBS.fetch("lockfile_push").fetch("permissions"))
  end

  def test_bundle_and_patch_must_agree_before_preparing_a_lockfile
    artifacts = File.join(@tmp, "copilot-fix-agent")
    FileUtils.mkdir_p(artifacts)
    git("bundle", "create", File.join(artifacts, "aw-fix.bundle"), @branch, "^#{@env.fetch("VALIDATED_SHA")}")
    patch = File.join(artifacts, "aw-fix.patch")
    File.write(patch, git("format-patch", "-1", "--stdout", @env.fetch("PUSHED_SHA")) + "\n")
    git("checkout", "--quiet", "--detach", @env.fetch("VALIDATED_SHA"))

    out, status = run_step(APPLY)
    assert status.success?, out
    assert_equal "tree=#{@env.fetch("TREE")}", File.read(@env.fetch("GITHUB_OUTPUT")).strip
    assert_equal @env.fetch("VALIDATED_SHA"), git("rev-parse", "HEAD")
    assert_equal git("show", "#{@env.fetch("PUSHED_SHA")}:package.json"), File.read(File.join(@tmp, "copilot-fix-next.json"))

    write("package.json", '{"dependencies":{"example":"3.0.0"}}')
    git("commit", "-qam", "Alternative dependency update")
    File.write(patch, git("format-patch", "-1", "--stdout", "HEAD") + "\n")
    git("checkout", "--quiet", "--detach", @env.fetch("VALIDATED_SHA"))
    _, status = run_step(APPLY)
    refute status.success?
    refute_match(/^tree=/, File.read(@env.fetch("GITHUB_OUTPUT")))
  end

  def test_analysis_without_a_patch_skips_lockfile_preparation
    FileUtils.mkdir_p(File.join(@tmp, "copilot-fix-agent"))
    out, status = run_step(APPLY)
    assert status.success?, out
    assert_empty File.read(@env.fetch("GITHUB_OUTPUT"))
  end

  def test_pushes_only_prepared_blob_and_can_retry_after_response_loss
    out, status = run_step(PUSH)
    assert status.success?, out
    first = tip
    assert_equal @env.fetch("PUSHED_SHA"), git("rev-parse", "#{first}^")
    assert_equal @env.fetch("LOCKFILE"), git("diff", "--name-only", "#{first}^", first)
    assert_equal @env.fetch("LOCK_BLOB"), git("rev-parse", "#{first}:package-lock.json")
    out, status = run_step(PUSH)
    assert status.success?, out
    assert_equal first, tip
    assert_equal "head_sha=#{first}", File.read(@env.fetch("GITHUB_OUTPUT")).strip
  end

  def test_existing_lockfile_needs_no_follow_up_commit
    @env["LOCK_BLOB"] = ""
    out, status = run_step(PUSH)
    assert status.success?, out
    assert_equal @env.fetch("PUSHED_SHA"), tip
    assert_equal "head_sha=#{tip}", File.read(@env.fetch("GITHUB_OUTPUT")).strip
  end

  def test_moved_branch_keeps_its_new_head
    git("commit", "--allow-empty", "-qm", "Concurrent change")
    other = git("rev-parse", "HEAD")
    git("push", "--quiet", @remote, "HEAD:refs/heads/#{@branch}")
    git("checkout", "--quiet", "--detach", @env.fetch("PUSHED_SHA"))
    _, status = run_step(PUSH)
    refute status.success?
    assert_equal other, tip
  end

  def test_mismatched_artifact_or_tree_does_not_update_the_branch
    %w[LOCK_BLOB TREE].each do |key|
      expected = @env.fetch(key)
      @env[key] = "0" * 40
      _, status = run_step(PUSH)
      refute status.success?, key
      assert_equal @env.fetch("PUSHED_SHA"), tip
      @env[key] = expected
    end
  end
end
