const { test } = require('node:test')
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const script = path.join(__dirname, 'prefetch-pnpm.sh')

function run(version) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'prefetch-pnpm-'))
  const bin = path.join(root, 'bin')
  const cache = path.join(root, 'cache')
  fs.mkdirSync(bin)
  fs.writeFileSync(path.join(root, 'packages'), '@navikt/example@1.2.3\n')
  fs.writeFileSync(path.join(bin, 'pnpm'), '#!/bin/sh\n[ "$1" = "--version" ] && { echo "$PNPM_VERSION"; exit 0; }\nexit 0\n')
  fs.writeFileSync(path.join(bin, 'curl'), '#!/bin/sh\nprintf \'{"name":"@navikt/example","time":{"1.2.3":"2020-01-01T00:00:00Z"}}\\n\'\n')
  fs.chmodSync(path.join(bin, 'pnpm'), 0o755)
  fs.chmodSync(path.join(bin, 'curl'), 0o755)
  const result = spawnSync('bash', [script], {
    cwd: root,
    env: {
      ...process.env,
      PATH: `${bin}:${process.env.PATH}`,
      PNPM_VERSION: version,
      pnpm_config_cache_dir: cache,
      NPM_AUTH_TOKEN: 'synthetic-token',
    },
    encoding: 'utf8',
  })

  try {
    const registryDir = version.startsWith('12.')
      ? 'https%3A+npm.pkg.github.com'
      : 'npm.pkg.github.com'
    const metadata = path.join(cache, 'v11/metadata-full', registryDir, '@navikt/example.jsonl')
    return { ...result, metadata: fs.existsSync(metadata) ? fs.readFileSync(metadata, 'utf8') : '' }
  } finally {
    fs.rmSync(root, { recursive: true })
  }
}

test('prefetches complete registry metadata to the pnpm 11 cache location', () => {
  const result = run('11.3.0')
  assert.equal(result.status, 0, result.stdout + result.stderr)
  assert.match(result.metadata, /"time":/)
})

test('prefetches complete registry metadata to the pnpm 12 URL-keyed cache location', () => {
  const result = run('12.4.1')
  assert.equal(result.status, 0, result.stdout + result.stderr)
  assert.match(result.metadata, /"time":/)
})

test('rejects a pnpm major whose metadata cache layout is not verified', () => {
  const result = run('13.0.0')
  assert.notEqual(result.status, 0)
  assert.match(result.stdout, /Unsupported pnpm metadata cache version/)
})
