'use strict'

const test = require('node:test')
const assert = require('node:assert/strict')
const { ISSUE_MARKER, ISSUE_TITLE, compareReports, syncIssue } = require('./constraint-check.js')

const LZ4 = 'at.yawk.lz4:lz4-java'
const SNAPPY = 'org.xerial.snappy:snappy-java'

function configuration({ selected = {}, constraints = [], unresolved = [] } = {}) {
  return { selected, constraints, unresolved }
}

function floor(module, version) {
  return { module, configuration: 'implementation', version, reason: null }
}

function reports(entries) {
  return new Map(Object.entries(entries))
}

test('a floor is removable when every configuration selects the same version without it', () => {
  const findings = compareReports(
    reports({
      ':': {
        runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' }, constraints: [floor(LZ4, '1.15.0')] }),
        testRuntimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' }, constraints: [floor(LZ4, '1.15.0')] }),
      },
    }),
    reports({
      ':': {
        runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' } }),
        testRuntimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' } }),
      },
    }),
  )
  assert.equal(findings.length, 1)
  assert.equal(findings[0].removable, true)
  assert.deepEqual(findings[0].floors, ['1.15.0'])
  assert.deepEqual(findings[0].declaredIn, ['implementation'])
})

test('a floor is needed when one configuration in another project changes without it', () => {
  const findings = compareReports(
    reports({
      ':app': { runtimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' }, constraints: [floor(SNAPPY, '1.1.10.8')] }) },
      ':kafka': { testRuntimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' } }) },
    }),
    reports({
      ':app': { runtimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' } }) },
      ':kafka': { testRuntimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.7' } }) },
    }),
  )
  assert.equal(findings[0].removable, false)
  assert.deepEqual(findings[0].changedIn, [':kafka testRuntimeClasspath'])
})

test('a floor on a module that is no longer in the graph is removable', () => {
  const findings = compareReports(
    reports({ ':': { runtimeClasspath: configuration({ constraints: [floor(SNAPPY, '1.1.10.8')] }) } }),
    reports({ ':': { runtimeClasspath: configuration() } }),
  )
  assert.equal(findings[0].removable, true)
  assert.deepEqual(findings[0].selected, [])
})

test('a module that leaves the graph without the constraint counts as unchanged', () => {
  const findings = compareReports(
    reports({ ':': { runtimeClasspath: configuration({ selected: { [SNAPPY]: '1.1.10.8' }, constraints: [floor(SNAPPY, '1.1.10.8')] }) } }),
    reports({ ':': { runtimeClasspath: configuration() } }),
  )
  assert.equal(findings[0].removable, true)
})

test('no floor is removable when another configuration cannot resolve without the constraints', () => {
  const findings = compareReports(
    reports({
      ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' }, constraints: [floor(LZ4, '1.15.0')] }) },
      ':other': { testRuntimeClasspath: configuration() },
    }),
    reports({
      ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.15.0' } }) },
      ':other': { testRuntimeClasspath: configuration({ unresolved: ['com.example:lib'] }) },
    }),
  )
  assert.equal(findings[0].removable, false)
  assert.equal(findings[0].incomplete, true)
  assert.deepEqual(findings[0].changedIn, [':other testRuntimeClasspath'])
})

test('a floor is needed when the build cannot resolve without the constraints', () => {
  const findings = compareReports(
    reports({ ':': { runtimeClasspath: configuration({ constraints: [floor(SNAPPY, '1.1.10.8')] }) } }),
    reports({ ':': { runtimeClasspath: configuration({ unresolved: ['org.xerial.snappy:snappy-java'] }) } }),
  )
  assert.equal(findings[0].removable, false)
})

test('modules without a declared constraint are not reported', () => {
  const findings = compareReports(
    reports({ ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.8.0' } }) } }),
    reports({ ':': { runtimeClasspath: configuration({ selected: { [LZ4]: '1.8.0' } }) } }),
  )
  assert.deepEqual(findings, [])
})

test('an unresolvable build fails instead of reporting', () => {
  assert.throws(
    () =>
      compareReports(
        reports({ ':': { runtimeClasspath: configuration({ unresolved: ['com.example:missing'] }) } }),
        reports({ ':': { runtimeClasspath: configuration() } }),
      ),
    /kan ikke løses/,
  )
})

function fakeGitHub(openIssues = []) {
  const calls = []
  const record = (name) => async (args) => {
    calls.push({ name, args })
    return { data: { number: 42 } }
  }
  const github = {
    paginate: async (_method, args) => {
      calls.push({ name: 'list', args })
      return openIssues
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
  runId: 1,
  sha: 'abcdef0123456789',
}
const core = { info: () => {} }
const removable = [
  { module: LZ4, removable: true, floors: ['1.15.0'], selected: ['1.15.0'], declaredIn: ['implementation'] },
]

test('syncIssue creates the issue when a floor is removable', async () => {
  const { github, calls } = fakeGitHub()
  await syncIssue({ github, context, core, findings: removable, configurations: ['runtimeClasspath'] })
  assert.equal(calls[0].args.creator, 'github-actions[bot]')
  const create = calls.find((c) => c.name === 'create')
  assert.equal(create.args.title, ISSUE_TITLE)
  assert.ok(create.args.body.startsWith(ISSUE_MARKER))
  assert.match(create.args.body, /at\.yawk\.lz4:lz4-java/)
})

test('syncIssue leaves an issue alone when only the run changed', async () => {
  const { github: first, calls: firstCalls } = fakeGitHub()
  await syncIssue({ github: first, context, core, findings: removable, configurations: ['runtimeClasspath'] })
  const body = firstCalls.find((c) => c.name === 'create').args.body

  const { github, calls } = fakeGitHub([{ number: 7, body }])
  await syncIssue({
    github,
    context: { ...context, runId: 2, sha: '1234567890abcdef' },
    core,
    findings: removable,
    configurations: ['runtimeClasspath'],
  })
  assert.deepEqual(calls.map((c) => c.name), ['list'])
})

test('syncIssue updates the issue when the list changes', async () => {
  const { github, calls } = fakeGitHub([{ number: 7, body: `${ISSUE_MARKER}\nold list` }])
  await syncIssue({ github, context, core, findings: removable, configurations: ['runtimeClasspath'] })
  assert.deepEqual(calls.map((c) => c.name), ['list', 'update'])
  assert.equal(calls[1].args.issue_number, 7)
  assert.match(calls[1].args.body, /at\.yawk\.lz4:lz4-java/)
})

test('syncIssue leaves the issue alone when the result is incomplete', async () => {
  const { github, calls } = fakeGitHub([{ number: 7, body: `${ISSUE_MARKER}\nold list` }])
  await syncIssue({
    github,
    context,
    core: { ...core, warning: () => {} },
    findings: [{ ...removable[0], removable: false, incomplete: true }],
    configurations: ['runtimeClasspath'],
  })
  assert.deepEqual(calls, [])
})

test('syncIssue closes the issue when nothing is removable any more', async () => {
  const { github, calls } = fakeGitHub([
    { number: 7, body: `${ISSUE_MARKER}\nold` },
    { number: 8, body: 'unrelated' },
  ])
  await syncIssue({ github, context, core, findings: [], configurations: ['runtimeClasspath'] })
  assert.deepEqual(calls.map((c) => c.name), ['list', 'comment', 'update'])
  assert.equal(calls[2].args.issue_number, 7)
  assert.equal(calls[2].args.state, 'closed')
})
