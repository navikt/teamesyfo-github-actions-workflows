# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class AgentInstallTest < Minitest::Test
  shared = File.expand_path("../workflows/shared/dependabot-copilot-fix.md", __dir__)
  steps = YAML.safe_load(File.read(shared).split(/^---\s*$/, 3).fetch(1)).fetch("pre-agent-steps")
  DOWNLOAD = steps.find { |step| step["id"] == "install_tools" }
  NODE_VERSION_STEP = steps.find { |step| step["id"] == "node_version" }
  PNPM_SETUP = steps.find { |step| step.fetch("uses", "").start_with?("pnpm/action-setup@") }
  SETUP_NODE = steps.find { |step| step.fetch("uses", "").include?("actions/setup-node@") }
  INSTALL_STEP = steps.find { |step| step.fetch("env", {}).key?("NPM_AUTH_TOKEN") }
  INSTALL = INSTALL_STEP.fetch("run")
  CHECKOUT = steps.find { |step| step.fetch("run", "").include?('git checkout -B "$HEAD_REF" "$HEAD_SHA"') }.fetch("run")

  def setup
    @root = Dir.mktmpdir("agent-install")
    @repo = File.join(@root, "consumer")
    bin = File.join(@root, "bin")
    FileUtils.mkdir_p([@repo, bin])
    @env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "RUNNER_TEMP" => @root, "DEFAULT_BRANCH" => "main",
             "GITHUB_REF" => "refs/heads/main", "HEAD_REF" => "dependabot/fixture",
             "NODE_VERSION" => "24",
             "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1" }
    %w[curl gh corepack npm pnpm].each do |name|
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
    stage_tools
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

  def test_installs_using_the_selectors_artifact
    assert_equal "${{ needs.pre_activation.outputs.tools_artifact }}", DOWNLOAD.fetch("with").fetch("artifact-ids")
    assert_equal "${{ runner.temp }}/copilot-fix-tools", DOWNLOAD.fetch("with").fetch("path")
    assert_equal true, DOWNLOAD.fetch("with").fetch("merge-multiple")
    assert_includes DOWNLOAD.fetch("if"), "github.ref == format('refs/heads/{0}', github.event.repository.default_branch)"
    assert_includes DOWNLOAD.fetch("if"), "needs.pre_activation.outputs.tools_artifact != ''"
    assert_equal "steps.install_tools.outcome == 'success'", INSTALL_STEP.fetch("if")
    assert_includes NODE_VERSION_STEP.fetch("run"), "node-version.js"
    assert_equal "73e46992e05b19abd31f2f3c20e0e7370d762115", PNPM_SETUP.fetch("uses").split("@").last
    assert_equal false, PNPM_SETUP.fetch("with").fetch("run_install")
    assert_equal "${{ steps.node_version.outputs.version }}", SETUP_NODE.fetch("with").fetch("node-version")
    action = YAML.safe_load(File.read(File.expand_path("../../actions/dependabot-automerge/copilot-fix/action.yaml", __dir__)))
    tool_upload = action.fetch("runs").fetch("steps").find { |step| step["id"] == "tools" }
    assert_includes tool_upload.fetch("with").fetch("path"), "node-version.js"
    refute_includes INSTALL, "corepack pnpm"
    assert_includes INSTALL, "pnpm install --frozen-lockfile"

    @env["HEAD_SHA"] = @env.fetch("GITHUB_SHA")
    stage_tools
    record_npm
    refute_includes command("bash", "-c", INSTALL), "::warning::"
    assert_equal "ci --ignore-scripts --no-audit --no-fund\n", File.read(File.join(@root, "calls"))
  end

  # Dependabot updates the package.json of a package in an npm workspace.
  def test_reproduces_the_lockfile_for_a_workspace_manifest
    manifest = File.join(@repo, "packages/app/package.json")
    FileUtils.mkdir_p(File.dirname(manifest))
    File.write(manifest, '{"name":"app","dependencies":{"left-pad":"1.2.0"}}')
    git("add", ".")
    git("commit", "-qm", "Workspace package")
    @env["GITHUB_SHA"] = git("rev-parse", "HEAD")
    git("switch", "-qC", @env.fetch("HEAD_REF"))
    File.write(manifest, '{"name":"app","dependencies":{"left-pad":"1.3.0"}}')
    File.write(File.join(@repo, "packages/app/index.js"), "module.exports = 1\n")
    git("add", ".")
    git("commit", "-qm", "Bump left-pad")
    @env["HEAD_SHA"] = git("rev-parse", "HEAD")
    git("switch", "-q", "main")
    stage_tools
    record_npm
    refute_includes command("bash", "-c", INSTALL), "::warning::"
    calls = File.read(File.join(@root, "calls")).lines(chomp: true)
    assert_equal ["install --package-lock=true --package-lock-only --ignore-scripts --no-audit --no-fund",
                  "ci --ignore-scripts --no-audit --no-fund"], calls
    assert_includes File.read(manifest), "1.2.0"
  end

  # The registry can resolve newer versions than Dependabot did. The log must show what differs.
  def test_logs_the_difference_and_skips_when_the_prs_lockfile_cannot_be_reproduced
    manifest = File.join(@repo, "packages/app/package.json")
    FileUtils.mkdir_p(File.dirname(manifest))
    File.write(manifest, '{"name":"app","dependencies":{"left-pad":"1.2.0"}}')
    git("add", ".")
    git("commit", "-qm", "Workspace package")
    @env["GITHUB_SHA"] = git("rev-parse", "HEAD")
    git("switch", "-qC", @env.fetch("HEAD_REF"))
    File.write(manifest, '{"name":"app","dependencies":{"left-pad":"1.3.0"}}')
    File.write(File.join(@repo, "package-lock.json"), '{"lockfileVersion":3,"fromPr":true}')
    git("commit", "-qam", "Bump left-pad")
    @env["HEAD_SHA"] = git("rev-parse", "HEAD")
    git("switch", "-q", "main")
    stage_tools
    record_npm
    output = command("bash", "-c", INSTALL)
    assert_includes output, '-{"lockfileVersion":3,"fromPr":true}'
    assert_includes output, '+{"lockfileVersion":3}'
    assert_includes output, "Lockfila avviker fra det betrodde pakkeoppsettet"
    assert_equal ["install --package-lock=true --package-lock-only --ignore-scripts --no-audit --no-fund"],
                 File.read(File.join(@root, "calls")).lines(chomp: true)
    assert_equal '{"lockfileVersion":3}', File.read(File.join(@repo, "package-lock.json"))
  end

  def stage_tools
    source = File.expand_path("../../actions/dependabot-automerge/copilot-fix", __dir__)
    staged = File.join(@root, "copilot-fix-tools")
    FileUtils.mkdir_p(staged)
    %w[manifests.js package-json.js lockfile.sh check-pnpm-config.rb node-version.js].each { |file| FileUtils.cp(File.join(source, file), staged) }
  end

  def record_npm
    File.write(File.join(@root, "bin", "npm"), <<~'SH')
      #!/bin/sh
      printf '%s\n' "$*" >> "$RUNNER_TEMP/calls"
    SH
  end

  def test_skips_registry_install_on_pr_configuration_change
    assert_includes command("bash", "-c", INSTALL), "Repooppsettet avviker"
    refute File.exist?(File.join(@root, "calls"))
    assert_equal @env.fetch("GITHUB_SHA"), git("rev-parse", "HEAD")
    command("bash", "-c", CHECKOUT)
    assert_equal @env.fetch("HEAD_SHA"), git("rev-parse", "HEAD")
  end

  def test_skips_registry_install_when_the_trusted_node_version_changed
    @env["NODE_VERSION"] = "26"
    assert_includes command("bash", "-c", INSTALL), "Node.js-versjonen har endret seg"
    refute File.exist?(File.join(@root, "calls"))
  end

  def test_skips_registry_install_on_a_dispatch_from_another_branch
    @env["GITHUB_REF"] = "refs/heads/pilot"
    assert_includes command("bash", "-c", INSTALL), "default-branch"
    refute File.exist?(File.join(@root, "calls"))
  end
end
