const { test } = require('node:test')
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const sha = 'a'.repeat(40)

// Runs the script with a gh that answers with the given check runs.
function classify(checkRuns) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'code-scanning-'))
  fs.writeFileSync(path.join(dir, 'runs.json'), JSON.stringify([{ check_runs: checkRuns }]))
  fs.writeFileSync(path.join(dir, 'gh'), `#!/bin/sh\ncat "${dir}/runs.json"\n`, { mode: 0o755 })
  try {
    return execFileSync('bash', [path.join(__dirname, 'code-scanning.sh')], {
      env: { ...process.env, PATH: `${dir}:${process.env.PATH}`, GITHUB_REPOSITORY: 'navikt/app', HEAD_SHA: sha },
    }).toString().trim()
  } finally {
    fs.rmSync(dir, { recursive: true })
  }
}

const codeql = (conclusion, title, summary = '') => ({
  name: 'CodeQL', app: { slug: 'github-advanced-security' }, head_sha: sha, status: 'completed', conclusion, output: { title, summary },
})

test('default setup that skipped the Dependabot PR leaves the analysis to the local scan', () => {
  assert.equal(classify([codeql('neutral', '2 configurations not found')]), 'absent')
  assert.equal(classify([codeql('neutral', '1 configuration not found')]), 'absent')
})

test('any other neutral or failed aggregate check fails', () => {
  assert.equal(classify([codeql('neutral', 'Analysis incomplete')]), 'failure')
  assert.equal(classify([codeql('failure', '2 configurations not found')]), 'failure')
  assert.equal(classify([codeql('neutral', '2 configurations not found'), codeql('failure', '1 new alert')]), 'failure')
})

test('a successful aggregate check and a missing check keep their meaning', () => {
  assert.equal(classify([codeql('success', 'No new alerts')]), 'success')
  assert.equal(classify([]), 'absent')
})
