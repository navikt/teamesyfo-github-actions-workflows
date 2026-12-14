const { test } = require('node:test')
const assert = require('node:assert/strict')
const { execFileSync, spawnSync } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const script = path.join(__dirname, 'install-pnpm.sh')

// Runs the script on a PR that updates a dependency and changes one more file.
// The helper scripts are stubbed, so only the check of the PR's files decides.
function install(file, content) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'install-pnpm-'))
  const project = path.join(root, 'project')
  const workspace = path.join(root, 'workspace')
  const tools = path.join(workspace, 'workflow/actions/dependabot-automerge/copilot-fix')
  const scripts = path.join(workspace, 'workflow/.github/scripts/dependency-validation')
  const write = (name, text) => {
    fs.mkdirSync(path.dirname(path.join(project, name)), { recursive: true })
    fs.writeFileSync(path.join(project, name), text)
  }
  for (const dir of [tools, scripts, path.join(root, 'temp')]) fs.mkdirSync(dir, { recursive: true })
  fs.writeFileSync(path.join(tools, 'package-json.js'), "require('fs').appendFileSync(process.env.GITHUB_OUTPUT, 'lockfile=pnpm-lock.yaml\\n')\n")
  fs.writeFileSync(path.join(tools, 'check-pnpm-config.rb'), '')
  fs.writeFileSync(path.join(scripts, 'registry-packages.rb'), '')
  const git = (...args) => execFileSync('git', ['-c', 'user.name=test', '-c', 'user.email=test@example.invalid', ...args], { cwd: project, encoding: 'utf8' }).trim()
  try {
    const manifest = (version) => JSON.stringify({ packageManager: 'pnpm@11.0.0', dependencies: { example: version } })
    write('package.json', manifest('1.0.0'))
    write('pnpm-lock.yaml', "lockfileVersion: '9.0'\n")
    write('.npmrc', '')
    write('nais/app.yaml', 'replicas: 1\n')
    git('init', '-q', '-b', 'main')
    git('add', '-A')
    git('commit', '-q', '-m', 'base')
    git('checkout', '-q', '-b', 'pr')
    write('package.json', manifest('2.0.0'))
    write(file, content)
    git('add', '-A')
    git('commit', '-q', '-m', 'pr')
    const head = git('rev-parse', 'HEAD')
    git('checkout', '-q', 'main')
    return spawnSync('bash', [script], {
      cwd: project,
      env: { ...process.env, HEAD_SHA: head, GITHUB_WORKSPACE: workspace, RUNNER_TEMP: path.join(root, 'temp') },
      encoding: 'utf8',
    })
  } finally {
    fs.rmSync(root, { recursive: true })
  }
}

test('a fix in the Nais manifests does not stop the install', () => {
  for (const file of ['nais/app.yaml', '.nais/app.yaml']) {
    const result = install(file, 'replicas: 2\n')
    assert.equal(result.status, 0, result.stdout + result.stderr)
  }
})

test('other package configuration still needs a manual check', () => {
  const result = install('.npmrc', 'registry=https://example.invalid/\n')
  assert.notEqual(result.status, 0)
  assert.match(result.stdout, /Pakkeoppsettet har endret seg/)
})
