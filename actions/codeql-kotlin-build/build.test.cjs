const { test } = require('node:test')
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const script = path.join(__dirname, 'run-build.sh')
const tooNew = 'Kotlin version 2.5.0 is too recent. CodeQL currently supports versions below 2.4.30.'

function run(command, tools = 'linked') {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'codeql-kotlin-build-'))
  const output = path.join(root, 'output')
  const result = spawnSync('bash', [script], {
    env: { ...process.env, COMMAND: command, CODEQL_TOOLS: tools, GITHUB_OUTPUT: output, RUNNER_TEMP: root },
    encoding: 'utf8',
  })

  try {
    return { ...result, output: fs.existsSync(output) ? fs.readFileSync(output, 'utf8') : '' }
  } finally {
    fs.rmSync(root, { recursive: true })
  }
}

test('marks a successful Kotlin build as supported', () => {
  const result = run('echo build-ok')
  assert.equal(result.status, 0, result.stdout + result.stderr)
  assert.equal(result.output, 'kotlin-too-new=false\n')
})

test('requests nightly CodeQL only for the recognized too-new Kotlin failure', () => {
  const result = run(`echo '${tooNew}'; exit 1`)
  assert.equal(result.status, 0, result.stdout + result.stderr)
  assert.match(result.output, /kotlin-too-new=true/)
})

test('does not suppress the too-new Kotlin failure when already using nightly', () => {
  const result = run(`echo '${tooNew}'; exit 1`, 'nightly')
  assert.notEqual(result.status, 0)
  assert.equal(result.output, '')
})

test('does not suppress unrelated build failures', () => {
  const result = run('echo compilation-failed; exit 1')
  assert.notEqual(result.status, 0)
  assert.equal(result.output, '')
})
