# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class AgentInstallTest < Minitest::Test
  shared = File.expand_path("../workflows/shared/dependabot-copilot-fix.md", __dir__)
  steps = YAML.safe_load(File.read(shared).split(/^---\s*$/, 3).fetch(1)).fetch("pre-agent-steps")
  INSTALL = steps.find { |step| step.fetch("env", {}).key?("NPM_AUTH_TOKEN") }.fetch("run")
  CHECKOUT = steps.find { |step| step.fetch("run", "").include?('git checkout -B "$HEAD_REF" "$HEAD_SHA"') }.fetch("run")

  def setup
    @root = Dir.mktmpdir("agent-install")
    @repo = File.join(@root, "consumer")
    bin = File.join(@root, "bin")
    FileUtils.mkdir_p([@repo, bin])
    @env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "RUNNER_TEMP" => @root, "DEFAULT_BRANCH" => "main",
             "SOURCE_SHA" => "a" * 40, "GITHUB_REF" => "refs/heads/main", "HEAD_REF" => "dependabot/fixture",
             "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1" }
    %w[curl gh corepack npm].each do |name|
      file = File.join(bin, name)
      File.write(file, "#!/bin/sh\n echo invoked >> \"$RUNNER_TEMP/calls\"\n exit 1\n")
      File.chmod(0o755, file)
    end
    git("init", "-q", "-b", "main")
    git("config", "user.name", "Fixture")
    git("config", "user.email", "fixture@example.invalid")
    File.write(File.join(@repo, ".npmrc"), "registry=https://registry.npmjs.org/\n")
    File.write(File.join(@repo, "package.json"), '{"name":"fixture","version":"1.0.0"}')
    File.write(File.join(@repo, "package-lock.json"), '{"lockfileVersion":3}')
    git("add", ".")
    git("commit", "-qm", "Default configuration")
    @env["GITHUB_SHA"] = git("rev-parse", "HEAD")
    git("switch", "-qc", @env.fetch("HEAD_REF"))
    File.write(File.join(@repo, ".npmrc"), "fund=false\n")
    git("commit", "-qam", "Change repository configuration")
    @env["HEAD_SHA"] = git("rev-parse", "HEAD")
    git("switch", "-q", "main")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def command(*args)
    output, status = Open3.capture2e(@env, *args, chdir: @repo)
    assert status.success?, output
    output.strip
  end

  def git(*args)
    command("git", *args)
  end

  def test_skips_registry_install_on_pr_configuration_change
    assert_includes command("bash", "-c", INSTALL), "Repooppsettet avviker"
    refute File.exist?(File.join(@root, "calls"))
    assert_equal @env.fetch("GITHUB_SHA"), git("rev-parse", "HEAD")
    command("bash", "-c", CHECKOUT)
    assert_equal @env.fetch("HEAD_SHA"), git("rev-parse", "HEAD")
  end

  def test_skips_registry_install_on_a_dispatch_from_another_branch
    @env["GITHUB_REF"] = "refs/heads/pilot"
    assert_includes command("bash", "-c", INSTALL), "default-branch"
    refute File.exist?(File.join(@root, "calls"))
  end
end
