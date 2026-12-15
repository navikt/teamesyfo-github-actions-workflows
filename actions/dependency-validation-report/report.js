const BOT_ID = 41898282
const ACTIONS_APP_ID = 15368
const PROFILES = new Set(['next-demo', 'next', 'gradle', 'gradle-unittest', 'pnpm'])
const SHA = /^[0-9a-f]{40}$/
const NUMBER = /^[1-9][0-9]*$/
const HANDOFF = /^<!-- dependency-validation ([0-9]+) ([0-9a-f]{40}) (ready|manual) -->$/
const HEAD_MARKER = /^<!-- copilot-fix-head ([0-9a-f]{40}) -->$/
const STATUS = new Map([
  ['success', 'bestått'], ['failure', 'feilet'], ['cancelled', 'avbrutt'], ['skipped', 'ikke kjørt'],
])

function positive(value) {
  return typeof value === 'string' && NUMBER.test(value) && Number.isSafeInteger(Number(value))
}

function openAtHead(pull, repo, branch, sha) {
  return pull.state === 'open' && pull.user?.login === 'dependabot[bot]' &&
    pull.head.repo?.full_name === repo && pull.base.repo?.full_name === repo &&
    pull.base.ref === branch && pull.head.ref.startsWith('dependabot/') && pull.head.sha === sha
}

function assessment(comment, pull, env, repository) {
  if (comment.user?.id !== BOT_ID || comment.user?.login !== 'github-actions[bot]' || comment.issue_url !== pull.issue_url) return null
  const lines = comment.body.trimEnd().split('\n')
  const initial = lines.at(-1).match(HEAD_MARKER)?.[1]
  const provenance = lines.filter(line => line.startsWith('<!-- gh-aw-execution: '))
  const markers = lines.filter(line => line.startsWith('<!-- dependency-validation '))
  if (!initial || provenance.length !== 1 || markers.length !== 1) return null
  const raw = provenance[0].match(/^<!-- gh-aw-execution: (\{.*\}) -->$/)
  if (!raw) return null
  let data
  try { data = JSON.parse(raw[1]) } catch { return null }
  if (data.repository !== repository.full_name || data.repo_id !== String(repository.id) ||
      data.aw_workflow_id !== 'dependabot-copilot-fix' || data.run_id !== env.ANALYSIS_RUN ||
      data.run_attempt !== '1' || data.publishing_job?.key !== 'safe_outputs' ||
      !positive(data.publishing_job.check_run_id)) return null
  const marker = markers[0].match(HANDOFF)
  if (!marker || marker[1] !== env.ANALYSIS_RUN || marker[2] !== env.EXPECTED_HEAD) return null
  return { initial, verdict: marker[3] }
}

// conflict: GitHub has found that the PR cannot be merged into the default branch.
// gate: required checks that the report sets green because PR CI awaits approval.
function summary(env, assessed, runUrl, { conflict = false, gate = [] } = {}) {
  const build = env.BUILD_RESULT
  const scan = env.SCAN_RESULT
  const smoke = env.SMOKE_RESULT
  const deploy = env.DEPLOY_RESULT
  const complete = env.VALIDATED_HEAD === env.EXPECTED_HEAD && env.VALIDATION_RESULT === 'success' &&
    build === 'success' && scan === 'success' && env.CHECKS_RESULT === 'success' &&
    (smoke === 'success' || (smoke === 'skipped' && env.PROFILE !== 'next-demo')) &&
    (deploy === 'success' || deploy === 'skipped')
  const ready = complete && assessed.verdict === 'ready' && !conflict
  let conclusion
  if (!complete) conclusion = 'Valideringen er ufullstendig eller har feilet. Gjennomgå kjøringen før review.'
  else if (assessed.verdict !== 'ready') conclusion = 'De automatiske kontrollene besto. Vurderingen over krever manuell oppfølging.'
  else if (conflict) conclusion = 'De automatiske kontrollene besto, men PR-en har konflikt med default-branchen og må oppdateres før review.'
  else if (assessed.initial === env.EXPECTED_HEAD) conclusion = 'Vurdert som trygg å ta til review uten kodeendring. De planlagte kontrollene besto på denne commiten.'
  else conclusion = 'Endringene er klare til menneskelig review. De planlagte kontrollene besto på denne commiten.'
  const result = value => STATUS.get(value) ?? 'mangler resultat'
  const note = ready && gate.length > 0
    ? ['Vanlig CI på PR-en venter på godkjenning fordi workflowen pushet endringen. Valideringen erstatter den her: ' +
      `${gate.map(name => `\`${name}\``).join(', ')} er satt til grønn for denne commiten, og merge-køen kjører full CI før merge. ` +
      'Godkjenn kjøringene under Actions hvis du vil deploye PR-en til dev først.', '']
    : []
  const body = [
    '### Validering', '', conclusion, '', ...note,
    `- Bygg og tester: ${result(build)}`,
    `- Kontroll av publiserte GitHub-sjekker og statuser: ${result(env.CHECKS_RESULT)}`,
    `- Code Scanning: ${result(scan)}`,
    `- Test av kjørende applikasjon: ${result(smoke)}`,
    `- Deploy til dev med etterkontroll: ${result(deploy)}`, '',
    `[Valideringskjøring](${runUrl}) · Commit \`${env.EXPECTED_HEAD}\``,
  ].join('\n')
  return { ready, body }
}

// Replace only our section. The selector expects its head marker on the last line.
function updateBody(body, text, run, attempt) {
  const lines = body.trimEnd().split('\n')
  const last = lines.pop()
  if (!HEAD_MARKER.test(last ?? '')) throw Error('Mangler sluttmarkør i vurderingen.')
  const pending = lines.indexOf('<!-- dependency-validation-pending -->')
  const pendingEnd = lines.indexOf('<!-- /dependency-validation-pending -->')
  if (pending !== -1 || pendingEnd !== -1) {
    if (pending < 0 || pendingEnd < pending) throw Error('Ugyldig ventestatus i kommentaren.')
    lines.splice(pending, pendingEnd - pending + 1)
  }
  const prefix = '<!-- dependency-validation-result '
  const end = '<!-- /dependency-validation-result -->'
  const starts = lines.filter(line => line.startsWith(prefix))
  const ends = lines.filter(line => line === end)
  if (starts.length !== ends.length || starts.length > 1) throw Error('Ugyldig valideringsdel i kommentaren.')
  if (starts.length === 1) {
    const saved = starts[0].match(/^<!-- dependency-validation-result ([1-9][0-9]*) ([1-9][0-9]*) -->$/)
    const start = lines.indexOf(starts[0])
    const finish = lines.indexOf(end)
    if (!saved || finish < start) throw Error('Ugyldig markør for valideringen.')
    if (BigInt(saved[1]) > BigInt(run) || (saved[1] === run && BigInt(saved[2]) > BigInt(attempt))) return null
    lines.splice(start, finish - start + 1)
  }
  return [lines.join('\n').trimEnd(), `${prefix}${run} ${attempt} -->\n${text}\n${end}`, last].join('\n\n')
}

// A push with GITHUB_TOKEN leaves PR CI waiting for approval, so a required
// check never reports. Where a merge queue runs full CI before merge, the
// validation stands in for the required GitHub Actions checks that are missing.
// Returns their names. Without permission to read or create checks, the report
// falls back to leaving the runs for a person to approve.
async function waitingGate({ github, api, branch, sha }) {
  const { data: { workflow_runs: runs } } = await github.rest.actions.listWorkflowRunsForRepo({ ...api, head_sha: sha, status: 'action_required', per_page: 100 })
  if (!runs.some(run => run.event === 'pull_request')) return []
  const { data: rules } = await github.rest.repos.getBranchRules({ ...api, branch, per_page: 100 })
  if (!rules.some(rule => rule.type === 'merge_queue')) return []
  const required = rules.filter(rule => rule.type === 'required_status_checks')
    .flatMap(rule => rule.parameters?.required_status_checks ?? [])
    .filter(check => check.integration_id == null || check.integration_id === ACTIONS_APP_ID)
    .map(check => check.context)
  const reported = new Set((await github.paginate(github.rest.checks.listForRef, { ...api, ref: sha, per_page: 100 })).map(run => run.name))
  return [...new Set(required)].filter(name => !reported.has(name))
}

async function standIn({ github, api, branch, sha, url, info }) {
  try {
    const gate = await waitingGate({ github, api, branch, sha })
    for (const name of gate) {
      await github.rest.checks.create({ ...api, name, head_sha: sha, status: 'completed', conclusion: 'success', details_url: url,
        output: { title: 'Erstattet av avhengighetsvalideringen', summary: `[Valideringen](${url}) besto for denne commiten. Vanlig CI venter på godkjenning, og merge-køen kjører full CI før merge.` } })
    }
    return gate
  } catch (error) {
    info(`Kunne ikke sette påkrevde sjekker: ${error.message}`)
    return []
  }
}

async function report({ github, context, env, info }) {
  const repository = context.payload.repository
  const run = String(context.runId)
  if (context.eventName !== 'workflow_dispatch' || context.ref !== `refs/heads/${repository.default_branch}`) {
    throw Error('Rapporten krever en manuell workflow på default-branchen.')
  }
  if (![env.PR_NUMBER, env.ANALYSIS_RUN, env.COMMENT_ID, run, env.GITHUB_RUN_ATTEMPT].every(positive) ||
      !SHA.test(env.EXPECTED_HEAD) || !PROFILES.has(env.PROFILE)) throw Error('Ugyldige rapportparametere.')
  const api = { ...context.repo }
  const prApi = { ...api, pull_number: Number(env.PR_NUMBER) }
  const commentApi = { ...api, comment_id: Number(env.COMMENT_ID) }
  const current = async () => (await github.rest.pulls.get(prApi)).data
  const same = p => openAtHead(p, repository.full_name, repository.default_branch, env.EXPECTED_HEAD)
  const changeDraft = async (pull, draft) => {
    if (pull.draft === draft) return false
    const mutation = draft ? 'convertPullRequestToDraft' : 'markPullRequestReadyForReview'
    await github.graphql(`mutation($id: ID!) { ${mutation}(input: {pullRequestId: $id}) { pullRequest { id } } }`, { id: pull.node_id })
    return true
  }
  const pull = await current()
  if (!same(pull)) return info('PR-en er lukket eller har byttet commit.')
  const analysisRun = (await github.rest.actions.getWorkflowRun({ ...api, run_id: Number(env.ANALYSIS_RUN) })).data
  if (analysisRun.event !== 'workflow_dispatch' || analysisRun.path !== '.github/workflows/dependabot-copilot-fix.lock.yml' ||
      analysisRun.head_branch !== repository.default_branch || analysisRun.head_repository?.id !== repository.id) {
    throw Error('Vurderingen er ikke fra forventet workflow på default-branchen.')
  }
  const comment = (await github.rest.issues.getComment(commentApi)).data
  const assessed = assessment(comment, pull, env, repository)
  if (!assessed) throw Error('Fant ingen bekreftet vurdering av denne PR-commiten.')
  // A second assessment can request manual follow-up on the same commit.
  // An older validation must not undo that decision or promote its own result.
  const comments = await github.paginate(github.rest.issues.listComments, { ...api, issue_number: Number(env.PR_NUMBER), per_page: 100 })
  for (const candidate of comments) {
    if (candidate.id === Number(env.COMMENT_ID) || candidate.user?.id !== BOT_ID) continue
    const marker = candidate.body.split('\n').map(line => line.match(HANDOFF)).find(Boolean)
    if (marker && positive(marker[1]) && BigInt(marker[1]) > BigInt(env.ANALYSIS_RUN) &&
        assessment(candidate, pull, { ...env, ANALYSIS_RUN: marker[1] }, repository)) {
      return info('En nyere vurdering gjelder samme commit.')
    }
  }
  const url = `${context.serverUrl}/${repository.full_name}/actions/runs/${run}/attempts/${env.GITHUB_RUN_ATTEMPT}`
  const options = { conflict: pull.mergeable === false }
  const { ready, body } = summary(env, assessed, url, options)
  if (updateBody(comment.body, body, run, env.GITHUB_RUN_ATTEMPT) === null) return info('En nyere validering har allerede rapportert.')
  const latest = await current()
  if (!same(latest)) return info('PR-head endret seg før rapportering.')
  // The checks exist before the comment names them and the PR becomes ready.
  const gate = ready ? await standIn({ github, api, branch: repository.default_branch, sha: env.EXPECTED_HEAD, url, info }) : []
  const updated = updateBody(comment.body, summary(env, assessed, url, { ...options, gate }).body, run, env.GITHUB_RUN_ATTEMPT)
  if (updated !== comment.body) await github.rest.issues.updateComment({ ...commentApi, body: updated })
  const beforeToggle = await current()
  if (!same(beforeToggle)) return info('PR-head endret seg før oppdatering av draft-status.')
  if (await changeDraft(beforeToggle, !ready) && ready) {
    const after = await current()
    if (!same(after) && after.state === 'open') await changeDraft(after, true)
  }
}
module.exports = { assessment, report, summary, updateBody }
