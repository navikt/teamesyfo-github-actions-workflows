'use strict'

const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { spawnSync } = require('node:child_process')
const { ISSUE_TITLE, compareReports, issueMarker, renderSummary, report, syncIssue, validateResult } = require('./constraint-check.js')

const CLI = path.join(__dirname, 'constraint-check.js')
const LZ4 = 'at.yawk.lz4:lz4-java'
const SNAPPY = 'org.xerial.snappy:snappy-java'
const MODULES = [LZ4, SNAPPY]

function configuration({ selected = {}, constraints = [], unresolved = [] } = {}) {
  return { selected, constraints, unresolved }
}

function floor(module, version) {
  return { module, configuration: 'implementation', version, reason: null }
}

function projects(entries) {
  return new Map(Object.entries(entries))
}

function without(entries) {
  return new Map(Object.entries(entries).map(([module, reports]) => [module, projects(reports)]))
}

test('a floor is removable when every configuration selects the same version without it', () => {
  const result = compareReports(
    projects({
      ':': {
        runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' }, constraints: [floor(LZ4, '1.15.0')] }),
        testRuntimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' }, constraints: [floor(LZ4, '1.15.0')] }),
      },
    }),
    without({
      [LZ4]: {
        ':': {
          runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' } }),
          testRuntimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' } }),
        },
      },
    }),
  )
  assert.equal(result.complete, true)
  assert.equal(result.findings.length, 1)
  assert.equal(result.findings[0].removable, true)
  assert.deepEqual(result.findings[0].floors, ['1.15.0'])
  assert.deepEqual(result.findings[0].declaredIn, ['implementation'])
})

test('each floor is judged only by the run without its own constraint', () => {
  const withAll = projects({
    ':': {
      runtimeClasspath: configuration({
        selected: { [LZ4]: '1.15.0', [SNAPPY]: '1.1.10.8' },
        constraints: [floor(LZ4, '1.15.0'), floor(SNAPPY, '1.1.10.8')],
      }),
    },
  })
  const result = compareReports(
    withAll,
    without({
      [LZ4]: { ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.10.1', [SNAPPY]: '1.1.10.8' } }) } },
      [SNAPPY]: { ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0', [SNAPPY]: '1.1.10.7' } }) } },
    }),
  )
  assert.deepEqual(
    result.findings.map((f) => [f.module, f.removable]),
    [
      [LZ4, false],
      [SNAPPY, false],
    ],
  )
})

test('a floor is needed when one configuration in another project changes without it', () => {
  const result = compareReports(
    projects({
      ':app': { runtimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' }, constraints: [floor(SNAPPY, '1.1.10.8')] }) },
      ':kafka': { testRuntimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' } }) },
    }),
    without({
      [SNAPPY]: {
        ':app': { runtimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' } }) },
        ':kafka': { testRuntimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.7' } }) },
      },
    }),
  )
  assert.equal(result.findings[0].removable, false)
  assert.deepEqual(result.findings[0].changedIn, [':kafka testRuntimeClasspath'])
})

test('a module that is not in the graph without its constraint counts as unchanged', () => {
  const result = compareReports(
    projects({ ':': { runtimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' }, constraints: [floor(SNAPPY, '1.1.10.8')] }) } }),
    without({ [SNAPPY]: { ':': { runtimeClasspath: configuration() } } }),
  )
  assert.equal(result.findings[0].removable, true)
})

test('a configuration that cannot be resolved without one constraint stops every recommendation', () => {
  const result = compareReports(
    projects({
      ':': {
        runtimeClasspath: configuration({
          selected: { [LZ4]: '1.15.0', [SNAPPY]: '1.1.10.8' },
          constraints: [floor(LZ4, '1.15.0'), floor(SNAPPY, '1.1.10.8')],
        }),
      },
      ':other': { testRuntimeClasspath: configuration() },
    }),
    without({
      [LZ4]: {
        ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0', [SNAPPY]: '1.1.10.8' } }) },
        ':other': { testRuntimeClasspath: configuration({ unresolved: ['com.example:lib'] }) },
      },
      [SNAPPY]: {
        ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0', [SNAPPY]: '1.1.10.8' } }) },
        ':other': { testRuntimeClasspath: configuration() },
      },
    }),
  )
  assert.equal(result.complete, false)
  assert.deepEqual(
    result.findings.map((f) => [f.module, f.removable, f.incomplete]),
    [
      [LZ4, false, true],
      [SNAPPY, false, false],
    ],
  )
})

test('modules without a declared constraint are not reported', () => {
  const result = compareReports(
    projects({ ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.8.0' } }) } }),
    without({}),
  )
  assert.deepEqual(result, { complete: true, findings: [] })
})

test('a baseline that cannot be resolved gives an incomplete result', (t) => {
  t.mock.method(console, 'error', () => {})
  const result = compareReports(
    projects({
      ':': {
        runtimeClasspath: configuration({
          selected: { [LZ4]: '1.15.0' },
          constraints: [floor(LZ4, '1.15.0')],
          unresolved: ['com.example:missing'],
        }),
      },
    }),
    without({}),
  )
  assert.deepEqual(result, { complete: false, findings: [] })
})

test('a constraint that is still there without it makes the result incomplete', () => {
  const result = compareReports(
    projects({ ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' }, constraints: [floor(LZ4, '1.15.0')] }) } }),
    without({
      [LZ4]: { ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' }, constraints: [floor(LZ4, '1.15.0')] }) } },
    }),
  )
  assert.equal(result.complete, false)
  assert.equal(result.findings[0].removable, false)
})

test('the CLI writes an incomplete result without per-module runs when the baseline cannot be resolved', () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'constraint-check-'))
  try {
    fs.mkdirSync(path.join(directory, 'with'))
    fs.writeFileSync(
      path.join(directory, 'with', '%3A.json'),
      JSON.stringify({
        project: ':',
        removed: null,
        configurations: {
          runtimeClasspath: configuration({ constraints: [floor(LZ4, '1.15.0')], unresolved: ['com.example:missing'] }),
        },
      }),
    )
    const output = path.join(directory, 'result.json')
    const run = spawnSync(process.execPath, [CLI, 'declared', path.join(directory, 'with'), output], { encoding: 'utf8' })
    assert.equal(run.status, 3)
    assert.equal(run.stdout.includes('com.example:missing'), false)
    assert.deepEqual(JSON.parse(fs.readFileSync(output, 'utf8')), { complete: false, findings: [] })
  } finally {
    fs.rmSync(directory, { recursive: true, force: true })
  }
})

const removableFinding = {
  module: LZ4,
  removable: true,
  incomplete: false,
  floors: ['1.15.0'],
  selected: ['1.15.0'],
  selectedWithout: ['1.15.0'],
  declaredIn: ['implementation'],
  changedIn: [],
}
const removable = { complete: true, findings: [removableFinding] }

test('validateResult rejects findings that could change the Markdown or name another module', () => {
  assert.deepEqual(validateResult(removable, MODULES), removable)
  const rejects = (value, modules = MODULES) => {
    assert.throws(
      () => validateResult(value, modules),
      (error) => /Ugyldig/.test(error.message) && !error.message.includes('#') && !error.message.includes('`'),
    )
  }
  rejects({ ...removable, findings: [{ ...removableFinding, floors: ['1.0`\n# x'] }] })
  rejects({ ...removable, findings: [{ ...removableFinding, declaredIn: ['a | b'] }] })
  rejects({ ...removable, findings: [{ ...removableFinding, module: 'evil:mod' }] })
  rejects({ ...removable, findings: [{ ...removableFinding, module: '`a`:#b' }] }, ['`a`:#b'])
  rejects({ complete: true, findings: [{ ...removableFinding, incomplete: true }] })
  rejects({ complete: false, findings: [removableFinding] })
  rejects([removableFinding])
})

test('the summary of an incomplete result gives no verdict per module', () => {
  const summary = renderSummary(
    { complete: false, findings: [{ ...removableFinding, removable: false, incomplete: true }] },
    { configurations: ['runtimeClasspath'] },
  )
  assert.match(summary, /kunne ikke løse/)
  assert.doesNotMatch(summary, /lz4-java/)
})

function fakeGitHub(issues = []) {
  const calls = []
  const record = (name) => async (args) => {
    calls.push({ name, args })
    return { data: { number: 42 } }
  }
  const github = {
    paginate: async (_method, args) => {
      calls.push({ name: 'list', args })
      return issues
    },
    rest: {
      issues: {
        listForRepo: () => {},
        create: record('create'),
        update: record('update'),
        createComment: record('comment'),
      },
    },
  }
  return { github, calls }
}

const context = {
  repo: { owner: 'navikt', repo: 'app' },
  serverUrl: 'https://github.com',
  runId: 100,
  sha: 'abcdef0123456789',
}
const core = { info: () => {}, warning: () => {} }
const configurations = ['runtimeClasspath']

test('syncIssue creates the issue when a floor is removable', async () => {
  const { github, calls } = fakeGitHub()
  await syncIssue({ github, context, core, result: removable, configurations })
  assert.equal(calls[0].args.creator, 'github-actions[bot]')
  assert.equal(calls[0].args.state, 'all')
  const create = calls.find((c) => c.name === 'create')
  assert.equal(create.args.title, ISSUE_TITLE)
  assert.ok(create.args.body.startsWith(issueMarker(100)))
  assert.match(create.args.body, /at\.yawk\.lz4:lz4-java/)
})

test('syncIssue updates the open issue', async () => {
  const { github, calls } = fakeGitHub([{ number: 7, state: 'open', body: `${issueMarker(90)}\nold list` }])
  await syncIssue({ github, context, core, result: removable, configurations })
  assert.deepEqual(calls.map((c) => c.name), ['list', 'update'])
  assert.equal(calls[1].args.issue_number, 7)
  assert.ok(calls[1].args.body.startsWith(issueMarker(100)))
})

test('syncIssue ignores the result of a run older than the last one that wrote an issue', async () => {
  const { github, calls } = fakeGitHub([{ number: 7, state: 'closed', body: `${issueMarker(120)}\nclosed` }])
  await syncIssue({ github, context, core, result: removable, configurations })
  assert.deepEqual(calls.map((c) => c.name), ['list'])
})

test('report leaves the issue alone when the result is incomplete, also without findings', async () => {
  const { github, calls } = fakeGitHub([{ number: 7, state: 'open', body: `${issueMarker(90)}\nold list` }])
  await report({
    github,
    context,
    core,
    findings: JSON.stringify({ complete: false, findings: [] }),
    configurations: 'runtimeClasspath',
    modules: MODULES.join(' '),
  })
  assert.deepEqual(calls, [])
})

test('syncIssue closes the issue when nothing is removable any more', async () => {
  const { github, calls } = fakeGitHub([
    { number: 7, state: 'open', body: `${issueMarker(90)}\nold` },
    { number: 8, state: 'open', body: 'unrelated' },
  ])
  await syncIssue({ github, context, core, result: { complete: true, findings: [] }, configurations })
  assert.deepEqual(calls.map((c) => c.name), ['list', 'comment', 'update'])
  assert.equal(calls[2].args.issue_number, 7)
  assert.equal(calls[2].args.state, 'closed')
  assert.ok(calls[2].args.body.startsWith(issueMarker(100)))
})

test('report rejects output that is not valid JSON before it calls GitHub', async () => {
  const { github, calls } = fakeGitHub()
  await assert.rejects(
    report({ github, context, core, findings: 'not json', configurations: 'runtimeClasspath', modules: MODULES.join(' ') }),
    /Ugyldig/,
  )
  assert.deepEqual(calls, [])
})
