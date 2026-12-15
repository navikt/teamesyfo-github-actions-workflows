const { test } = require('node:test')
const assert = require('node:assert/strict')
const { report, summary, updateBody } = require('./report')

const sha = 'a'.repeat(40)
const other = 'b'.repeat(40)
const repo = 'navikt/test'
const issueUrl = 'https://api.github.com/repos/navikt/test/issues/17'
const metadata = { repository: repo, repo_id: '23', run_id: '100', run_attempt: '1', aw_workflow_id: 'dependabot-copilot-fix', publishing_job: { key: 'safe_outputs', check_run_id: '42' } }

function fixture({ verdict = 'ready', initial = sha, draft = true, head = sha } = {}) {
  const env = { PR_NUMBER: '17', EXPECTED_HEAD: sha, ANALYSIS_RUN: '100', COMMENT_ID: '22', GITHUB_RUN_ATTEMPT: '1',
    PROFILE: 'next-demo', VALIDATED_HEAD: sha, VALIDATION_RESULT: 'success', BUILD_RESULT: 'success',
    SCAN_RESULT: 'success', CHECKS_RESULT: 'success', SMOKE_RESULT: 'success', DEPLOY_RESULT: 'skipped' }
  const context = { eventName: 'workflow_dispatch', ref: 'refs/heads/main', repo: { owner: 'navikt', repo: 'test' },
    runId: 102, serverUrl: 'https://github.com', payload: { repository: { full_name: repo, default_branch: 'main', id: 23 } } }
  const pull = { state: 'open', user: { login: 'dependabot[bot]' }, issue_url: issueUrl, draft, node_id: 'PR123',
    head: { repo: { full_name: repo }, ref: 'dependabot/npm/date-fns', sha: head }, base: { repo: { full_name: repo }, ref: 'main' } }
  const comment = { issue_url: issueUrl, user: { login: 'github-actions[bot]', id: 41898282 },
    body: ['Vurderingen av migreringen.', `<!-- gh-aw-execution: ${JSON.stringify(metadata)} -->`,
      `<!-- dependency-validation 100 ${sha} ${verdict} -->`, '<!-- dependency-validation-pending -->\nAvventer validering.\n<!-- /dependency-validation-pending -->', `<!-- copilot-fix-head ${initial} -->`].join('\n\n') }
  const analysisRun = { event: 'workflow_dispatch', path: '.github/workflows/dependabot-copilot-fix.lock.yml', head_branch: 'main', head_repository: { id: 23 } }
  const writes = []
  const github = { paginate: async () => [], rest: {
    pulls: { get: async () => ({ data: structuredClone(pull) }) },
    actions: { getWorkflowRun: async () => ({ data: analysisRun }), listWorkflowRunsForRepo: async () => ({ data: { workflow_runs: [] } }) },
    issues: { getComment: async () => ({ data: structuredClone(comment) }),
      updateComment: async ({ body }) => { comment.body = body; writes.push('comment') } },
  }, graphql: async mutation => {
    pull.draft = mutation.includes('convertPullRequestToDraft'); writes.push(pull.draft ? 'draft' : 'ready')
  } }
  return { env, context, pull, comment, analysisRun, writes, github, invoke: () => report({ github, context, env, info: () => {} }) }
}

test('a no-change assessment names the validated commit, preserves the analysis and becomes ready once', async () => {
  const f = fixture()
  await f.invoke()
  await f.invoke()
  assert.deepEqual(f.writes, ['comment', 'ready'])
  assert.match(f.comment.body, /Vurdert som trygg å ta til review uten kodeendring/)
  assert.match(f.comment.body, /Deploy til dev med etterkontroll: ikke kjørt/)
  assert.ok(!f.comment.body.includes('Avventer validering'))
  assert.ok(f.comment.body.startsWith('Vurderingen av migreringen.'))
  assert.ok(f.comment.body.endsWith(`<!-- copilot-fix-head ${sha} -->`))
})

test('the generated lock commit is the reviewed head after a change', async () => {
  const f = fixture({ initial: other })
  await f.invoke()
  assert.deepEqual(f.writes, ['comment', 'ready'])
  assert.match(f.comment.body, /Endringene er klare/)
  assert.ok(!f.comment.body.includes('uten kodeendring'))
})

test('failed or missing results, wrong SHA or a manual verdict stay draft even after a retry', async () => {
  for (const changes of [{ BUILD_RESULT: 'failure' }, { SCAN_RESULT: '' }, { CHECKS_RESULT: 'failure' }, { SMOKE_RESULT: 'skipped' },
    { DEPLOY_RESULT: 'failure' }, { VALIDATED_HEAD: other }, { VALIDATION_RESULT: 'cancelled' }, {}]) {
    const f = fixture({ verdict: Object.keys(changes).length ? 'ready' : 'manual', draft: false })
    Object.assign(f.env, changes)
    await f.invoke()
    assert.deepEqual(f.writes, ['comment', 'draft'])
    assert.ok(!f.comment.body.includes('Vurdert som trygg'))
  }
})

test('files for a different PR, author, workflow or analysis run do not change status', async () => {
  for (const mutate of [f => { f.comment.issue_url += '0' }, f => { f.comment.user.id = 1 },
    f => { f.comment.body = f.comment.body.replace('"run_id":"100"', '"run_id":"20"') },
    f => { f.comment.body = f.comment.body.replace('"safe_outputs"', '"agent"') },
    f => { f.analysisRun.head_branch = 'test' }, f => { f.context.ref = 'refs/heads/dependabot/npm/example' }]) {
    const f = fixture()
    mutate(f)
    await assert.rejects(f.invoke)
    assert.deepEqual(f.writes, [])
  }
})

test('closed PR, moved head or another repository is skipped', async () => {
  for (const mutate of [f => { f.pull.head.sha = other }, f => { f.pull.state = 'closed' },
    f => { f.pull.head.repo.full_name = 'other/test' }]) {
    const f = fixture()
    mutate(f)
    await f.invoke()
    assert.deepEqual(f.writes, [])
  }
})

test('a head that moved during ready transition is returned to draft', async () => {
  const f = fixture()
  const toggle = f.github.graphql
  f.github.graphql = async query => { await toggle(query); f.pull.head.sha = other }
  await f.invoke()
  assert.deepEqual(f.writes, ['comment', 'ready', 'draft'])
})

test('a PR with a merge conflict stays draft after a successful validation', async () => {
  const f = fixture()
  f.pull.mergeable = false
  await f.invoke()
  assert.deepEqual(f.writes, ['comment'])
  assert.match(f.comment.body, /har konflikt med default-branchen/)
})

test('newer results replace the previous section, older runs and attempts leave it intact', () => {
  const f = fixture()
  const v1 = updateBody(f.comment.body, 'gamle resultater', '200', '1')
  const v2 = updateBody(v1, 'nye resultater', '200', '2')
  assert.ok(v2.includes('nye resultater') && !v2.includes('gamle resultater'))
  assert.equal(updateBody(v2, 'eldre', '199', '3'), null)
  assert.equal(updateBody(v2, 'eldre', '200', '1'), null)
  assert.throws(() => updateBody(v2.replace('<!-- /dependency-validation-result -->', ''), 'nye', '201', '1'))
})

test('a repo with no configured runtime smoke reports it explicitly', () => {
  const { env } = fixture()
  const result = summary({ ...env, PROFILE: 'gradle', SMOKE_RESULT: 'skipped' }, { initial: sha, verdict: 'ready' }, 'https://github.com')
  assert.equal(result.ready, true)
  assert.match(result.body, /Test av kjørende applikasjon: ikke kjørt/)
})

test('a newer authenticated assessment on the same commit takes precedence', async () => {
  const f = fixture()
  const next = structuredClone(f.comment)
  next.body = next.body.replace('"run_id":"100"', '"run_id":"101"').replace('validation 100 ', 'validation 101 ').replace(' ready -->', ' manual -->')
  f.github.paginate = async () => [next]
  await f.invoke()
  assert.deepEqual(f.writes, [])
})

// A push with GITHUB_TOKEN leaves PR CI waiting for approval.
function waitingCi(f, { rules = [{ type: 'merge_queue' }], checks = [] } = {}) {
  const created = []
  f.github.rest.actions.listWorkflowRunsForRepo = async ({ head_sha, status }) =>
    ({ data: { workflow_runs: head_sha === sha && status === 'action_required' ? [{ event: 'pull_request' }] : [] } })
  f.github.rest.repos = { getBranchRules: async () => ({ data: [...rules, { type: 'required_status_checks', parameters: { required_status_checks: [
    { context: 'jar-app / Merge gate', integration_id: 15368 }, { context: 'Test and lint' }, { context: 'Sonar', integration_id: 9 }] } }] }) }
  f.github.rest.checks = { listForRef() {}, create: async (check) => { created.push(check); f.writes.push('check') } }
  f.github.paginate = async method => method === f.github.rest.checks.listForRef ? checks : []
  return created
}

test('a ready PR whose CI awaits approval gets the missing required Actions checks from the merge queue rule', async () => {
  const f = fixture({ initial: other })
  const created = waitingCi(f, { checks: [{ name: 'Test and lint' }] })
  await f.invoke()
  assert.deepEqual(f.writes, ['check', 'comment', 'ready'])
  assert.deepEqual(created.map(({ name, head_sha, conclusion }) => ({ name, head_sha, conclusion })),
    [{ name: 'jar-app / Merge gate', head_sha: sha, conclusion: 'success' }])
  assert.match(f.comment.body, /Vanlig CI på PR-en venter på godkjenning/)
  assert.match(f.comment.body, /merge-køen kjører full CI/)
})

test('without permission to create checks the PR becomes ready without them, as before', async () => {
  const f = fixture({ initial: other })
  waitingCi(f)
  f.github.rest.checks.create = async () => { throw Object.assign(new Error('Resource not accessible by integration'), { status: 403 }) }
  await f.invoke()
  assert.deepEqual(f.writes, ['comment', 'ready'])
  assert.ok(!f.comment.body.includes('venter på godkjenning'))
})

test('no required check is set green without a merge queue, for a PR that stays draft or after a newer report', async () => {
  for (const [rules, verdict, newer] of [[[], 'ready', false], [undefined, 'manual', false], [undefined, 'ready', true]]) {
    const f = fixture({ initial: other, verdict })
    waitingCi(f, { rules })
    if (newer) f.comment.body = updateBody(f.comment.body, 'nyere', '103', '1')
    await f.invoke()
    assert.ok(!f.writes.includes('check'))
    assert.ok(!f.comment.body.includes('venter på godkjenning'))
  }
})
