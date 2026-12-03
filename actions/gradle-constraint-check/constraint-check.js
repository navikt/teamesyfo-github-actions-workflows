'use strict'

// Compares the reports from constraint-report.init.gradle with and without the
// checked constraints, and keeps one issue up to date with the constraints
// that have no effect. See docs/gradle-constraint-check.md.

const fs = require('node:fs')
const path = require('node:path')

const ISSUE_MARKER = '<!-- gradle-constraint-check -->'
const ISSUE_TITLE = 'Gradle-constraints som kan fjernes'
const ISSUE_AUTHOR = 'github-actions[bot]'

function readReports(directory) {
  if (!fs.existsSync(directory)) throw new Error(`Fant ingen Gradle-rapporter i ${directory}.`)
  const reports = new Map()
  for (const file of fs.readdirSync(directory).filter((name) => name.endsWith('.json')).sort()) {
    const report = JSON.parse(fs.readFileSync(path.join(directory, file), 'utf8'))
    reports.set(report.project, report.configurations || {})
  }
  if (reports.size === 0) throw new Error(`Fant ingen Gradle-rapporter i ${directory}.`)
  return reports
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

// A constraint can be removed when Gradle selects the same version of the
// module in every checked configuration of every project without it. A module
// that is not in the graph without the constraint counts as unchanged. If any
// checked configuration cannot be resolved without the constraints, the result
// is incomplete and no constraint counts as removable.
function compareReports(withConstraints, withoutConstraints) {
  const modules = new Map()
  const incomplete = []
  const moduleEntry = (module) => {
    if (!modules.has(module)) modules.set(module, { module, declarations: [], observations: [] })
    return modules.get(module)
  }

  for (const [project, configurations] of withConstraints) {
    const without = withoutConstraints.get(project)
    if (!without) throw new Error(`Rapporten uten constraints mangler prosjektet ${project}.`)

    for (const [configuration, report] of Object.entries(configurations)) {
      if (report.unresolved.length > 0) {
        throw new Error(
          `${project} ${configuration} kan ikke løses: ${report.unresolved.join(', ')}. Rett bygget før sjekken kan kjøre.`,
        )
      }
      const other = without[configuration]
      if (!other) throw new Error(`Rapporten uten constraints mangler ${project} ${configuration}.`)
      if (other.unresolved.length > 0) incomplete.push(location(project, configuration))

      for (const declaration of report.constraints) {
        moduleEntry(declaration.module).declarations.push({ project, ...declaration })
      }
      for (const module of unique([...Object.keys(report.selected), ...Object.keys(other.selected)])) {
        moduleEntry(module).observations.push({
          project,
          configuration,
          withConstraint: report.selected[module] ?? null,
          withoutConstraint: other.selected[module] ?? null,
        })
      }
    }
  }

  return [...modules.values()]
    .filter((entry) => entry.declarations.length > 0)
    .map((entry) => {
      const declarations = entry.declarations.filter(
        (declaration, index, all) => all.findIndex((other) => sameJson(other, declaration)) === index,
      )
      const changed = entry.observations.filter(
        (o) => o.withoutConstraint !== null && o.withoutConstraint !== o.withConstraint,
      )
      const changedIn = unique([...changed.map((o) => location(o.project, o.configuration)), ...incomplete]).sort()
      return {
        module: entry.module,
        removable: changedIn.length === 0,
        floors: unique(declarations.map((d) => d.version)).sort(),
        selected: unique(entry.observations.map((o) => o.withConstraint).filter(Boolean)).sort(),
        selectedWithout: unique(entry.observations.map((o) => o.withoutConstraint).filter(Boolean)).sort(),
        declaredIn: unique(declarations.map((d) => location(d.project, d.configuration))).sort(),
        changedIn,
        incomplete: incomplete.length > 0,
      }
    })
    .sort((a, b) => a.module.localeCompare(b.module))
}

function code(value) {
  return `\`${value}\``
}

function versions(values) {
  return values.length > 0 ? values.map(code).join(', ') : 'ikke i grafen'
}

function renderRemovable(findings) {
  const lines = [
    '| Modul | Constraint | Valgt versjon | Deklarert i |',
    '| --- | --- | --- | --- |',
  ]
  for (const finding of findings) {
    lines.push(
      `| ${code(finding.module)} | ${versions(finding.floors)} | ${versions(finding.selected)} | ${finding.declaredIn.map(code).join('<br>')} |`,
    )
  }
  return lines.join('\n')
}

function renderSummary(findings, { configurations }) {
  const removable = findings.filter((f) => f.removable)
  const needed = findings.filter((f) => !f.removable)
  const lines = ['## Gradle-constraints', '']
  if (findings.length === 0) {
    lines.push('Bygget har ingen constraints på modulene som ble sjekket.')
  }
  if (findings.some((f) => f.incomplete)) {
    lines.push(
      'Uten constraintene kunne Gradle ikke løse alle configurations. Ingen constraint anbefales fjernet før det er rettet.',
      '',
    )
  }
  if (removable.length > 0) {
    lines.push('Gradle velger samme versjon uten disse constraintene. De kan vurderes fjernet.', '', renderRemovable(removable), '')
  }
  if (needed.length > 0) {
    lines.push('Disse constraintene endrer fortsatt hvilken versjon Gradle velger:', '')
    for (const finding of needed) {
      lines.push(
        `- ${code(finding.module)}: ${versions(finding.selectedWithout)} uten constraint, ${versions(finding.selected)} med. Endres i ${finding.changedIn.map(code).join(', ')}.`,
      )
    }
    lines.push('')
  }
  lines.push(`Sjekkede configurations: ${configurations.map(code).join(', ')}.`)
  return lines.join('\n')
}

function renderIssueBody(findings, { configurations, runUrl, sha }) {
  return [
    ISSUE_MARKER,
    'Gradle velger samme versjon av disse modulene når constraintene fjernes. Constraintene kan vurderes fjernet.',
    '',
    renderRemovable(findings.filter((f) => f.removable)),
    '',
    `Sjekkede configurations: ${configurations.map(code).join(', ')}. Sist sjekket i [denne kjøringen](${runUrl}) på ${code(sha.slice(0, 7))}.`,
    '',
    'Før du fjerner en constraint, sjekk om den også ble lagt inn av en annen grunn, for eksempel fordi GitHubs avhengighetsgraf rapporterte en eldre versjon enn Gradle faktisk bruker. Workflowen oppdaterer dette issuet og lukker det når listen er tom. Se `docs/gradle-constraint-check.md` i `navikt/teamesyfo-github-actions-workflows`.',
  ].join('\n')
}

async function findIssue({ github, context }) {
  const issues = await github.paginate(github.rest.issues.listForRepo, {
    ...context.repo,
    state: 'open',
    creator: ISSUE_AUTHOR,
    per_page: 100,
  })
  return issues.find((issue) => !issue.pull_request && (issue.body || '').startsWith(ISSUE_MARKER)) || null
}

async function syncIssue({ github, context, core, findings, configurations }) {
  if (findings.some((f) => f.incomplete)) {
    core.warning('Resultatet er ufullstendig, så issuet blir stående som det er.')
    return
  }
  const removable = findings.filter((f) => f.removable)
  const existing = await findIssue({ github, context })
  const runUrl = `${context.serverUrl}/${context.repo.owner}/${context.repo.repo}/actions/runs/${context.runId}`

  if (removable.length === 0) {
    if (existing) {
      await github.rest.issues.createComment({
        ...context.repo,
        issue_number: existing.number,
        body: `Ingen av constraintene kan fjernes lenger. Lukket av [denne kjøringen](${runUrl}).`,
      })
      await github.rest.issues.update({ ...context.repo, issue_number: existing.number, state: 'closed', state_reason: 'completed' })
      core.info(`Lukket #${existing.number}.`)
    }
    return
  }

  const body = renderIssueBody(findings, { configurations, runUrl, sha: context.sha })
  if (existing) {
    // Only the run link and the SHA change between runs with the same result.
    const withoutRun = (text) => text.replace(/\[denne kjøringen\]\([^)]*\) på `[0-9a-f]+`/, '')
    if (withoutRun(existing.body || '') !== withoutRun(body)) {
      await github.rest.issues.update({ ...context.repo, issue_number: existing.number, body })
      core.info(`Oppdaterte #${existing.number}.`)
    } else {
      core.info(`#${existing.number} er allerede oppdatert.`)
    }
    return
  }
  const { data } = await github.rest.issues.create({ ...context.repo, title: ISSUE_TITLE, body })
  core.info(`Opprettet #${data.number}.`)
}

function configurationList(configurations) {
  return configurations.split(/[\s,]+/).filter(Boolean)
}

async function summarize({ core, findingsFile, configurations }) {
  const findings = JSON.parse(fs.readFileSync(findingsFile, 'utf8'))
  await core.summary.addRaw(renderSummary(findings, { configurations: configurationList(configurations) })).write()
  for (const finding of findings.filter((f) => f.removable)) {
    core.notice(`${finding.module}: Gradle velger ${versions(finding.selected)} også uten constrainten. Den kan vurderes fjernet.`)
  }
}

async function report({ github, context, core, findings, configurations }) {
  await syncIssue({ github, context, core, findings: JSON.parse(findings), configurations: configurationList(configurations) })
}

if (require.main === module) {
  const [command, withDir, withoutDir, output] = process.argv.slice(2)
  if (command !== 'compare' || !output) {
    console.error('Bruk: node constraint-check.js compare <med> <uten> <findings.json>')
    process.exit(2)
  }
  const findings = compareReports(readReports(withDir), readReports(withoutDir))
  fs.writeFileSync(output, JSON.stringify(findings, null, 2))
  console.log(JSON.stringify(findings, null, 2))
}

module.exports = {
  ISSUE_MARKER,
  ISSUE_TITLE,
  compareReports,
  readReports,
  renderIssueBody,
  renderSummary,
  report,
  summarize,
  syncIssue,
}
