'use strict'

// Compares the reports from constraint-report.init.gradle with and without
// the constraints on each checked module, and keeps one issue up to date with
// the constraints that have no effect. See docs/gradle-constraint-check.md.

const fs = require('node:fs')
const path = require('node:path')

const ISSUE_MARKER_PREFIX = '<!-- gradle-constraint-check'
const ISSUE_MARKER = /^<!-- gradle-constraint-check(?: run-id=(\d+))? -->/
const ISSUE_TITLE = 'Gradle-constraints som kan fjernes'
const ISSUE_AUTHOR = 'github-actions[bot]'
// Everything the issue shows comes from the caller's Gradle build. Only plain
// coordinates, versions and configuration names may reach the Markdown.
const SAFE_TEXT = /^[A-Za-z0-9 ._:+\-[\](),]{1,200}$/
const MODULE = /^[A-Za-z0-9._-]{1,100}:[A-Za-z0-9._-]{1,100}$/
const MAX_ITEMS = 200
const INCOMPLETE = Object.freeze({ complete: false, findings: [] })

function issueMarker(runId) {
  return `${ISSUE_MARKER_PREFIX} run-id=${runId} -->`
}

function readReports(directory) {
  if (!fs.existsSync(directory)) throw new Error(`Fant ingen Gradle-rapporter i ${directory}.`)
  const projects = new Map()
  let removed = null
  for (const file of fs.readdirSync(directory).filter((name) => name.endsWith('.json')).sort()) {
    const report = JSON.parse(fs.readFileSync(path.join(directory, file), 'utf8'))
    projects.set(report.project, report.configurations || {})
    removed = report.removed ?? null
  }
  if (projects.size === 0) throw new Error(`Fant ingen Gradle-rapporter i ${directory}.`)
  return { removed, projects }
}

function unique(values) {
  return [...new Set(values)]
}

function location(project, configuration) {
  return project === ':' ? configuration : `${project} ${configuration}`
}

function sameJson(a, b) {
  return JSON.stringify(a) === JSON.stringify(b)
}

function baselineResolved(withConstraints) {
  for (const configurations of withConstraints.values()) {
    for (const report of Object.values(configurations)) {
      if (report.unresolved.length > 0) return false
    }
  }
  return true
}

function declaredModules(withConstraints) {
  const modules = []
  for (const configurations of withConstraints.values()) {
    for (const report of Object.values(configurations)) {
      modules.push(...report.constraints.map((c) => c.module))
    }
  }
  return unique(modules).sort()
}

// A constraint can be removed when Gradle selects the same version of the
// module in every checked configuration of every project without it, while
// the constraints on the other modules stay in place. A module that is not in
// the graph without its constraint counts as unchanged. If a configuration
// cannot be resolved, with all constraints or without one of them, or still
// has the constraint that should be gone, the check is incomplete and no
// constraint counts as removable.
function compareReports(withConstraints, withoutConstraintOn) {
  const declarations = new Map()
  if (!baselineResolved(withConstraints)) return INCOMPLETE
  for (const [project, configurations] of withConstraints) {
    for (const [configuration, report] of Object.entries(configurations)) {
      for (const declaration of report.constraints) {
        if (!declarations.has(declaration.module)) declarations.set(declaration.module, [])
        declarations.get(declaration.module).push({ project, ...declaration })
      }
    }
  }

  const findings = [...declarations.keys()].sort().map((module) => {
    const without = withoutConstraintOn.get(module)
    if (!without) throw new Error(`Mangler rapporten uten constraint på ${module}.`)

    const observations = []
    const incomplete = []
    for (const [project, configurations] of withConstraints) {
      const otherProject = without.get(project)
      if (!otherProject) throw new Error(`Rapporten uten constraint på ${module} mangler prosjektet ${project}.`)
      for (const [configuration, report] of Object.entries(configurations)) {
        const other = otherProject[configuration]
        if (!other) throw new Error(`Rapporten uten constraint på ${module} mangler ${project} ${configuration}.`)
        // A constraint that is still there was added after the init script
        // removed the others, so the run says nothing about the module.
        if (other.unresolved.length > 0 || other.constraints.some((c) => c.module === module)) {
          incomplete.push(location(project, configuration))
        }
        observations.push({
          project,
          configuration,
          withConstraint: report.selected[module] ?? null,
          withoutConstraint: other.selected[module] ?? null,
        })
      }
    }

    const declared = declarations
      .get(module)
      .filter((declaration, index, all) => all.findIndex((other) => sameJson(other, declaration)) === index)
    const changed = observations.filter((o) => o.withoutConstraint !== null && o.withoutConstraint !== o.withConstraint)
    const changedIn = unique([...changed.map((o) => location(o.project, o.configuration)), ...incomplete]).sort()
    return {
      module,
      removable: changedIn.length === 0,
      incomplete: incomplete.length > 0,
      floors: unique(declared.map((d) => d.version || '(uten versjon)')).sort(),
      selected: unique(observations.map((o) => o.withConstraint).filter(Boolean)).sort(),
      selectedWithout: unique(observations.map((o) => o.withoutConstraint).filter(Boolean)).sort(),
      declaredIn: unique(declared.map((d) => location(d.project, d.configuration))).sort(),
      changedIn,
    }
  })

  const complete = findings.every((f) => !f.incomplete)
  return { complete, findings: complete ? findings : findings.map((f) => ({ ...f, removable: false })) }
}

function invalid(message) {
  throw new Error(`Ugyldig resultat fra Gradle-sjekken: ${message}`)
}

function safeList(value, name) {
  if (!Array.isArray(value) || value.length > MAX_ITEMS) invalid(`${name} er ikke en liste.`)
  for (const item of value) {
    if (typeof item !== 'string' || !SAFE_TEXT.test(item)) invalid(`${name} inneholder tekst som ikke er tillatt.`)
  }
  return value
}

// The report job gets the result as a job output from the job that ran the
// caller's build. Accept only the expected shape and plain text.
function validateResult(value, modules) {
  if (!value || typeof value !== 'object' || typeof value.complete !== 'boolean') invalid('mangler complete.')
  if (!Array.isArray(value.findings) || value.findings.length > MAX_ITEMS) invalid('mangler findings.')
  const allowed = new Set(modules)
  const findings = value.findings.map((finding) => {
    if (!finding || typeof finding !== 'object') invalid('et funn er ikke et objekt.')
    if (typeof finding.module !== 'string' || !MODULE.test(finding.module) || !allowed.has(finding.module)) {
      invalid('module er ikke en av de sjekkede modulene.')
    }
    if (typeof finding.removable !== 'boolean' || typeof finding.incomplete !== 'boolean') {
      invalid('et funn mangler removable eller incomplete.')
    }
    return {
      module: finding.module,
      removable: finding.removable,
      incomplete: finding.incomplete,
      floors: safeList(finding.floors, 'floors'),
      selected: safeList(finding.selected, 'selected'),
      selectedWithout: safeList(finding.selectedWithout, 'selectedWithout'),
      declaredIn: safeList(finding.declaredIn, 'declaredIn'),
      changedIn: safeList(finding.changedIn, 'changedIn'),
    }
  })
  if (value.complete && findings.some((f) => f.incomplete)) invalid('complete stemmer ikke med funnene.')
  if (!value.complete && findings.some((f) => f.removable)) invalid('et ufullstendig resultat anbefaler fjerning.')
  return { complete: value.complete, findings }
}

function splitList(value) {
  return (value || '').split(/[\s,]+/).filter(Boolean)
}

function code(value) {
  return `\`${value}\``
}

function versions(values) {
  return values.length > 0 ? values.map(code).join(', ') : 'ikke i grafen'
}

function renderRemovable(findings) {
  const lines = ['| Modul | Constraint | Valgt versjon | Deklarert i |', '| --- | --- | --- | --- |']
  for (const finding of findings) {
    lines.push(
      `| ${code(finding.module)} | ${versions(finding.floors)} | ${versions(finding.selected)} | ${finding.declaredIn.map(code).join('<br>')} |`,
    )
  }
  return lines.join('\n')
}

function renderSummary({ complete, findings }, { configurations }) {
  const removable = findings.filter((f) => f.removable)
  const needed = findings.filter((f) => !f.removable)
  const lines = ['## Gradle-constraints', '']
  if (!complete) {
    lines.push(
      'Gradle kunne ikke løse alle configurations, med alle constraints eller uten en av dem. Se loggen. Ingen constraint anbefales fjernet før det er rettet, og issuet blir stående som det er.',
      '',
    )
  } else if (findings.length === 0) {
    lines.push('Bygget har ingen constraints på modulene som ble sjekket.', '')
  }
  if (removable.length > 0) {
    lines.push('Gradle velger samme versjon uten disse constraintene. De kan vurderes fjernet.', '', renderRemovable(removable), '')
  }
  if (needed.length > 0) {
    lines.push('Disse constraintene trengs fortsatt:', '')
    for (const finding of needed) {
      lines.push(
        `- ${code(finding.module)}: ${versions(finding.selectedWithout)} uten constraint, ${versions(finding.selected)} med. Gjelder ${finding.changedIn.map(code).join(', ')}.`,
      )
    }
    lines.push('')
  }
  lines.push(`Sjekkede configurations: ${configurations.map(code).join(', ')}.`)
  return lines.join('\n')
}

function runUrlOf(context) {
  return `${context.serverUrl}/${context.repo.owner}/${context.repo.repo}/actions/runs/${context.runId}`
}

function renderIssueBody(findings, { configurations, context }) {
  return [
    issueMarker(context.runId),
    'Gradle velger samme versjon av disse modulene når constrainten på modulen fjernes. Constraintene kan vurderes fjernet.',
    '',
    renderRemovable(findings.filter((f) => f.removable)),
    '',
    `Sjekkede configurations: ${configurations.map(code).join(', ')}. Sist sjekket i [denne kjøringen](${runUrlOf(context)}) på ${code(context.sha.slice(0, 7))}.`,
    '',
    'Før du fjerner en constraint, sjekk om den også ble lagt inn av en annen grunn, for eksempel fordi GitHubs avhengighetsgraf rapporterte en eldre versjon enn Gradle faktisk bruker. Workflowen oppdaterer dette issuet og lukker det når listen er tom. Se `docs/gradle-constraint-check.md` i `navikt/teamesyfo-github-actions-workflows`.',
  ].join('\n')
}

function markerRunId(body) {
  const match = ISSUE_MARKER.exec(body || '')
  if (!match) return null
  return match[1] ? Number(match[1]) : 0
}

async function findIssues({ github, context }) {
  const issues = await github.paginate(github.rest.issues.listForRepo, {
    ...context.repo,
    state: 'all',
    creator: ISSUE_AUTHOR,
    per_page: 100,
  })
  return issues.filter((issue) => !issue.pull_request && markerRunId(issue.body) !== null)
}

async function syncIssue({ github, context, core, result, configurations }) {
  if (!result.complete) {
    core.warning('Resultatet er ufullstendig, så issuet blir stående som det er.')
    return
  }
  const issues = await findIssues({ github, context })
  const newest = Math.max(0, ...issues.map((issue) => markerRunId(issue.body)))
  if (newest > context.runId) {
    core.info(`En nyere kjøring (${newest}) har allerede oppdatert issuet. Dette resultatet er utdatert.`)
    return
  }
  const existing = issues.find((issue) => issue.state === 'open') || null
  const removable = result.findings.filter((f) => f.removable)

  if (removable.length === 0) {
    if (existing) {
      await github.rest.issues.createComment({
        ...context.repo,
        issue_number: existing.number,
        body: `Ingen av constraintene kan fjernes lenger. Lukket av [denne kjøringen](${runUrlOf(context)}).`,
      })
      await github.rest.issues.update({
        ...context.repo,
        issue_number: existing.number,
        body: existing.body.replace(ISSUE_MARKER, issueMarker(context.runId)),
        state: 'closed',
        state_reason: 'completed',
      })
      core.info(`Lukket #${existing.number}.`)
    }
    return
  }

  const body = renderIssueBody(result.findings, { configurations, context })
  if (existing) {
    await github.rest.issues.update({ ...context.repo, issue_number: existing.number, body })
    core.info(`Oppdaterte #${existing.number}.`)
    return
  }
  const { data } = await github.rest.issues.create({ ...context.repo, title: ISSUE_TITLE, body })
  core.info(`Opprettet #${data.number}.`)
}

async function summarize({ core, findingsFile, configurations, modules }) {
  const result = validateResult(JSON.parse(fs.readFileSync(findingsFile, 'utf8')), splitList(modules))
  await core.summary.addRaw(renderSummary(result, { configurations: splitList(configurations) })).write()
  if (!result.complete) core.warning('Gradle kunne ikke løse alle configurations. Ingen constraint anbefales fjernet.')
  for (const finding of result.findings.filter((f) => f.removable)) {
    core.notice(`${finding.module}: Gradle velger ${versions(finding.selected)} også uten constrainten. Den kan vurderes fjernet.`)
  }
}

async function report({ github, context, core, findings, configurations, modules }) {
  let parsed
  try {
    parsed = JSON.parse(findings)
  } catch {
    invalid('er ikke JSON.')
  }
  const result = validateResult(parsed, splitList(modules))
  const configurationList = safeList(splitList(configurations), 'configurations')
  await syncIssue({ github, context, core, result, configurations: configurationList })
}

function writeResult(output, result) {
  fs.writeFileSync(output, JSON.stringify(result, null, 2))
  // The values come from the caller's build and are checked before they are
  // shown anywhere, so the log gets only counts.
  const removable = result.findings.filter((f) => f.removable).length
  console.log(`complete=${result.complete} modules=${result.findings.length} removable=${removable}`)
}

// declared <with> <result.json>: prints the modules that have a constraint.
// If the baseline cannot be resolved, writes an incomplete result instead and
// exits with 3, so no per-module run is needed.
function main(args) {
  const [command, ...rest] = args
  if (command === 'declared' && rest.length === 2) {
    const [withDir, output] = rest
    const { projects } = readReports(withDir)
    if (!baselineResolved(projects)) {
      writeResult(output, INCOMPLETE)
      process.exit(3)
    }
    for (const module of declaredModules(projects)) console.log(module)
    return
  }
  if (command === 'compare' && rest.length >= 2) {
    const [withDir, output, ...withoutDirs] = rest
    const withoutConstraintOn = new Map()
    for (const directory of withoutDirs) {
      const { removed, projects } = readReports(directory)
      withoutConstraintOn.set(removed, projects)
    }
    writeResult(output, compareReports(readReports(withDir).projects, withoutConstraintOn))
    return
  }
  console.error('Bruk: node constraint-check.js declared <med> <resultat.json> | compare <med> <resultat.json> <uten>...')
  process.exit(2)
}

if (require.main === module) main(process.argv.slice(2))

module.exports = {
  ISSUE_TITLE,
  compareReports,
  declaredModules,
  issueMarker,
  readReports,
  renderIssueBody,
  renderSummary,
  report,
  summarize,
  syncIssue,
  validateResult,
}
