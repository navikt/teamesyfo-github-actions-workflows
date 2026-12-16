# Dependenator

Dependenator is a [GitHub Agentic Workflow](https://github.github.com/gh-aw/) for Dependabot pull requests with failing CI or updates that [automerge v2](dependabot-automerge.md) leaves for a human. Copilot reads the upstream release notes, the code and the CI logs. When the update needs a change, Copilot pushes one commit to the Dependabot branch. When that commit changes `package.json`, the workflow adds a commit with the new lockfile. It writes a comment with its analysis and a recommendation, or the workflow says that no analysis was published. In automatic mode, CI starts on the final commit. A human reviews and decides whether to merge.

Use [`/dependenator`](#request-an-assessment) to request a new assessment. If your repository still uses `/copilot-fix`, follow the [upgrade instructions](#update). The [pilot](https://github.com/navikt/teamesyfo-github-actions-workflows/issues/299) covered seven repositories.

The agent replaces the Copilot code review of these pull requests. A review that `github-actions[bot]` requests, as the `review` job of v2 does, gets no GitHub MCP tools and no web search, so it cannot read the upstream release notes. Set the v2 input `copilot-review: false` in a repository that runs this workflow.

## How it works

1. The consumer schedules the workflow on weekdays, Oslo time. Nightly consumers run two rounds, at staggered times during the 03 and 05 hours. The selector `actions/dependabot-automerge/copilot-fix` checks the open Dependabot pull requests, oldest first, without AI. It starts the workflow again with the number of the first pull request that qualifies. When no pull request qualifies, the agent does not start.
2. A pull request qualifies when a check run or workflow on its head fails or times out, a commit status reports failure or error, or when the [policy](dependabot-automerge.md#policy) of v2 leaves the update for a human. The selector uses the same `classifyUpdate` as v2. The newest Copilot review of the same update, if any, is passed to the agent as context.
3. The selector skips a pull request that targets another branch, comes from a fork, has commits from others than Dependabot, or changed while the selector read it. It skips a draft without the label `copilot-fix`. It also skips a pull request with the label, unless Dependabot has changed the update since the analysis, or has replaced a fix that the agent pushed, for example after the workflow set the branch back to Dependabot's commit. The workflow marks the analysis comment with the analysed commit (`<!-- copilot-fix-head <sha> -->`), and the selector compares its dependencies and versions with the head, as v2 does for Copilot reviews. In automatic mode the comment also names the head that was sent to validation. When that head has commits on top of the newest Dependabot commit below it, they are the fix, and a head with only Dependabot commits has lost it. The agent then gets the lost fix, without lockfiles, as a starting point. A merge commit in the fix gives no starting point. The selector waits with a lost fix until GitHub reports no conflict.
   When Dependabot has rebased a draft with the same update, the selector analyses it again once every check on the new head has finished and none failed, if the analysis recommended review or CI was red on the analysed head. A rebase can fix what kept the draft back, for example a conflict or a CI tool that did not yet support the update. Red CI after the rebase leaves the draft for a person, and v2 never merges a draft. Other assessments, such as a recommendation for manual follow-up with green CI or a failed analysis, wait for a new update or `/dependenator`.
4. Before it selects a pull request, the scheduled selector keeps the analysed pull requests moving, without AI:
   - Dependabot stops rebasing a pull request once someone else has pushed to it, and it ignores `@dependabot recreate` and `@dependabot rebase` from `github-actions[bot]`. When a pull request with the label has a conflict with the default branch, and the selector can find the agent's fix again, the job `reset_conflicts` makes the pull request a draft and moves the branch back to Dependabot's last commit, with an atomic update that fails if the branch has moved. It comments with the old head. Dependabot then resolves the conflict as for any of its pull requests, and the next run applies the lost fix on the new head. At most ten pull requests are reset per run. The selector can find the fix when the validation handoff names the current head, the commits that are not from Dependabot are from `github-actions[bot]`, repository activity confirms the bot pushed the head, Dependabot’s target commit is verified and the fix contains no merge commit. Even an empty human commit prevents the reset. Otherwise, for example in the manual modes or when a person has changed the pull request, the selector comments once for the head and asks a person to resolve the conflict. If Dependabot has not resolved the conflict two days after a reset, for example because it no longer rebases a pull request older than 30 days, the selector asks a person once to comment `@dependabot rebase`. When Dependabot's commit has no conflict after the reset, only the fix had one, and Dependabot does not rebase on its own. The selector then asks at once, because the fix would conflict again on the same commit. After the rebase, the agent applies the fix on top of the current default branch.
   - In automatic mode, a draft whose assessment recommends review, and whose validation found a failed or unfinished check, is validated again on the same head when every check and status on it is green and finished after the last validation. The report then decides as before.
5. The agent reads the release notes, changelog and migration guide between the two versions, through the GitHub tools for public repositories and `curl` against GitHub and a list of documentation sites, the code, the end of the log of each failed CI job and any Copilot review. It fixes what the update requires, and builds and tests locally. The workflow fetches the logs with `actions: read` before the agent starts, installs dependencies from the npm or pnpm lockfile with lifecycle scripts disabled, and provides a writable Gradle home and a copy of the JDK truststore, because the sandbox cannot write to `~/.gradle` and cannot read the JDK's `cacerts` link. For pnpm, it uses the version pinned in the trusted `package.json` and Node.js from `.nvmrc` or `engines.node`; repositories that declare neither keep the existing Node.js 24 fallback. The repository decides how in the section «Bygg og verifiser».
   The agent has the skills of [Grillmester](https://github.com/navikt/grillmester), installed with gh-aw `plugins:`, and loads `aksel`, `nav-platform`, `security-review`, `diagnosing-bugs` or `tdd` when the update touches their area. It does not use the Grillmester agents, which are made for interactive sessions.
6. Before a push, a separate `general-purpose` subagent reviews the committed diff read-only with the `review` skill, the upstream release notes and any instruction from `/dependenator` or a manual `workflow_dispatch` with `pr-number`, and returns a verdict. The agent fixes material findings and asks for one more review. It pushes only after a complete review of the exact commit with the verdict `APPROVED` or `CONCERNS`, every finding marked `material` or `minor`, and no material findings. `CHANGES_REQUIRED`, `MISSING_EVIDENCE`, an unmarked finding, and a missing, failed, incomplete or truncated review count as open findings. The review is advisory: the prompt controls it, and no technical gate stops the push when it is missing or fails. The gates are `allowed-files`, the [`package.json` check](#packagejson), the head check, threat detection, CI and human review. The agent pushes one commit to the branch. The push stops when the head of the pull request has moved since the selection, when the push changes other files than the [allowed files](#allowed-files), when the change to `package.json` is not allowed, or when threat detection finds a problem. The head check runs just before the push, so a commit that arrives between the check and the push is not caught.
7. The pull request gets the agent's comment: what changed upstream, what affects this repository, what it changed and ran, the verdict and material findings of the review before the push, a recommendation and the uncertainty. In automatic mode the same comment receives the validation results. The manual modes give instructions for starting CI after a push.
8. Last, the workflow checks the pull request again and sets the label `copilot-fix`, so the next run skips it. The outcomes are:
   - The head is no longer the validated commit, the agent's push or the workflow's commit on top of the push: no label. A later run analyses the new head. After a push, the workflow verifies the current head against the CI instruction for this run. A failed follow-up push leaves the pull request unlabelled. In automatic mode the run made the pull request a draft. When Dependabot has moved it and it has only Dependabot commits, the workflow makes it ready again, so v2 and the selector treat the new commit as usual.
   - The pull request has the agent's comment from this run: the label is set.
   - No comment from this run, for example because the agent failed or threat detection stopped the outputs: the workflow comments with a link to the run, then sets the label. Remove the label to try again. In automatic mode the comment names the analysed commit, so the selector does not take a failed analysis of a draft again before `/dependenator` or a new update from Dependabot.
   - The `package.json` check stopped the push: the workflow comments why, with a link to the run, then sets the label. The agent's analysis is not published.
   - A call to GitHub fails: the step fails without the label. A later run can take the pull request again if it still qualifies. If the agent already pushed, the selector skips the pull request, because it has a commit from someone other than Dependabot. Use `/dependenator` to run it again.
   - The run is cancelled before `finalize` starts: `finalize` does not run, so it adds no fallback comment, head marker or label. What the run already did stays, for example the agent's comment or push. If the agent pushed, the selector later skips the pull request for the same reason as above. Use `/dependenator` to run it again.
   The head is checked before the comment check and again just before the label is set. A commit that arrives in the short window between the last check and the label is not caught.
9. After a scheduled selection, the dispatched run starts the selector again when it finishes labelling. A comment or a manual dispatch with a PR number stops after that pull request. Only one run is active at a time per repository. The concurrency group uses `queue: max`, so waiting runs, also a `/dependenator` run, wait in order and are not replaced.
10. v2 does not merge the pull request after the push, because it has a commit that is not from Dependabot. A human must approve it.

## Allowed files

The agent may change source, test and configuration files in TypeScript, JavaScript, CSS, SCSS, Astro, GraphQL, JSON, Kotlin and Java anywhere in the repository, including workspace packages and Gradle subprojects, as well as test snapshots, every `build.gradle.kts`, the `libs.versions.toml` version catalogs, the root `package.json` and the Nais manifests in any `nais/` directory and in `.nais/`. gh-aw still blocks `.github/`, other top-level dot directories, lockfiles, other `package.json` files, `settings.gradle.kts`, `gradle.properties` and the other dependency manifests it protects. Files of other types, such as the Gradle wrapper, `.npmrc`, `pnpm-workspace.yaml`, Dockerfiles and shell scripts, are outside the allowlist. Before the push, `package_guard` checks every path in the agent's commit with the rules in [`manifests.js`](../actions/dependabot-automerge/copilot-fix/manifests.js), the same rules that validation uses. It stops files that the allowlist cannot exclude, such as `.pnpmfile.cjs` and files in `node_modules`. The prompt allows a configuration change only when the update requires it, and forbids disabling or weakening lint rules, tests, type checks or other checks. No technical gate enforces that rule; the reviewer must check it.

## package.json

The agent may change the root `package.json`, but only to remove a dependency or to give a dependency that is already there a new version from the registry, in `dependencies`, `devDependencies` and `peerDependencies`. The version must be a semver range, such as `^4.4.0`, or an npm alias to the same package. A new package, a package moved to another section, a change to `scripts` or any other field, a duplicate key, and a version that is a URL, a path, a git reference or a dist-tag are rejected. The rules are in [`package-json.js`](../actions/dependabot-automerge/copilot-fix/package-json.js).

1. When the agent requests a push, `package_guard` reads its bundle and applies each patch to a temporary Git index at the validated head. If either transport changes the root manifest, the supplied transports must produce the same tree. The original and proposed `package.json` must be regular files with the same mode.
2. The guard uses the common ancestor of the default branch and the validated head as its working copy. The pinned selector uploads its package-check scripts and shared install tools as a run artifact. The guard downloads that artifact by ID and validates both manifest changes. Using package configuration from that ancestor, npm or pnpm must reproduce the PR’s existing lockfile byte for byte before generating the agent’s lockfile. Both passes use lockfile-only mode with lifecycle scripts disabled. The job has read access to contents and packages. Changes to package configuration, unsupported files on the incoming branch, and lockfiles that cannot be reproduced require a manual update. In a workspace, every `package.json` that Dependabot or an earlier fix changed must pass the same check, and is taken from the validated head before the lockfile is reproduced. The rules for the incoming branch are in [`manifests.js`](../actions/dependabot-automerge/copilot-fix/manifests.js), which also guards the install before the agent starts and the validator's install. A push that only changes source code skips package resolution.
3. After `safe_outputs` pushes, the write job fetches the commit into a bare Git repository. It verifies ancestry, the approved tree and the prepared lockfile’s blob hash. It commits only that blob on top of the agent’s commit. A lease checks that the remote branch still points to the agent’s commit. Retrying after a lost push response produces the same commit.
4. The CI instruction checks the open PR's head before commenting. A failed follow-up tells the team to resolve the lockfile before starting CI. If a retry succeeds, it updates the same comment with the final commit and the repository's CI instructions.

The repository must have exactly one supported root lockfile, `pnpm-lock.yaml` or `package-lock.json`. Repositories with yarn, bun, deno or npm shrinkwrap lockfiles require manual manifest changes. The pnpm checks also reject pnpm hooks and `configDependencies`. Lockfiles and nested manifests remain protected from direct edits by the agent.

## Request an assessment

A team member with write access can comment on a Dependabot pull request:

```
/dependenator use the types from nav-dekoratoren-moduler and remove the unused import
```

The comment starts the selector, which checks the author's access without logging the author's name and that the pull request is from Dependabot, and starts the workflow with the text as an instruction. The pull request qualifies even when the agent has handled it before or it is a draft. The agent follows the instruction within the same rules and file limits, pushes one commit and comments. `/dependenator` without text asks for a new analysis. A manual `workflow_dispatch` can also pass `instruction`, but only together with `pr-number`. Without `pr-number`, the selector picks a pull request and starts the run without the instruction. Only new comments count, not edited ones. The organization pays for the run. Each command applies to one pull request. It never starts the queue.

## Overnight validation

Dependabot opens its normal pull requests first. Eligible patch and minor updates pass through the existing merge queue. A major or an update with additional code commits needs human review. In repositories with a production deployment on `main`, merging at night also releases at night.

With `ci-start: automatic`, the assessment runs on a draft PR. It records which upstream changes affect the repository, including when a major requires no edit. The workflow explicitly dispatches the consumer’s `dependency-validation.yaml` on its default branch with the final PR SHA, analysis run and comment ID. The final SHA includes the lockfile commit when one was needed.

The validator builds and tests that commit, checks code scanning and other GitHub checks, and records any configured runtime smoke test. CodeQL default setup does not analyse Dependabot pull requests and reports its check as neutral with «configurations not found». The validator then runs its own CodeQL scan of the commit. If the linked CodeQL bundle fails only because the Kotlin version is too new, it repeats the compatibility check with the nightly bundle and uses that same bundle for both base and PR scans. Other build failures remain failures. The report updates the original assessment with the results, commit and run link. An explicit recommendation for review and a successful validation make the PR ready, unless the PR has a conflict with the default branch. A failed check, missing evidence, a conflict or a recommendation for manual follow-up keeps it in draft. A moved head needs a new assessment. When a GitHub check was red or unfinished during validation and later turns green on the same head, the selector validates again. Retry another failed validation from its Actions run while the PR still has that head. Use `/dependenator` for a fresh assessment.

After a push with `GITHUB_TOKEN`, ordinary PR CI can wait for approval. Review the diff and approve the waiting run in Actions. The report never publishes substitute checks. Required checks and merge queue rules still apply. A conflict or unknown merge status keeps the PR in draft. Retry validation when GitHub confirms the head can merge.

Both pnpm installs use the same tools. The selector checks the merge base, files and manifests. A separate step requests only exact `@navikt` and `@nais` package versions from GitHub Packages, in a clean directory with a read-only token. The install uses the PR lockfile with frozen resolution, no token, no lifecycle scripts and no pnpm hooks. For pnpm 12, a temporary loopback endpoint serves the previously fetched registry metadata for the selected package names during installation. It never forwards requests. Validation keeps the selected version of Node.js and pnpm and disables automatic reinstalls before running project commands.

The prefetch step also saves publication dates in pnpm's metadata cache so the frozen install can enforce the repository's `minimumReleaseAge`. When upgrading pnpm to a new major, verify with an empty store and metadata cache that a mature private package installs and that pnpm rejects a version younger than the configured age.

The `next-demo` profile starts the built LPS application on an isolated runner and checks readiness and the form over HTTP. It uses synthetic data and performs no submission to the receiving backend. The demo runs full Biome lint. Its two existing missing-title findings on the unchanged Next.js and Vercel starter SVGs are recorded as baseline findings. A change to either file or another error fails the check. The comment identifies which runtime and deployment checks ran.

## Setup

1. Before migration, update the v2 workflow pin to a release that protects both the eSyfo and Dependenator repositories. Set `copilot-review: false` on the v2 caller in `.github/workflows/dependabot-automerge.yaml`.
2. Create the label `copilot-fix`.
3. Install the [gh-aw CLI](https://github.github.com/gh-aw/setup/cli/) and add `.github/workflows/dependabot-copilot-fix.md` from the [example](#consumer-workflow). Pin the selector and the import to the same full commit SHA, the commit of a [release](dependabot-automerge.md#releases) of this repository. The `package.json` check runs from the commit of the selector.
4. Run `gh aw compile dependabot-copilot-fix --approve` and commit the `.md`, the `.lock.yml` and `.github/aw/actions-lock.json`. `--approve` is needed the first time, because the compiler asks for approval of new actions.
5. Add `exclude-paths: [".github/workflows/*.lock.yml"]` to the `github-actions` entry in `dependabot.yml`. Otherwise Dependabot can move the selector pin in the `.lock.yml` away from the import. See [Caller workflow](dependabot-automerge.md#caller-workflow).
6. Choose `ci-start`:
   - `automatic` starts exact-commit validation for both changed and unchanged assessments. Install the [consumer validation workflow](templates/dependency-validation.yaml) as `.github/workflows/dependency-validation.yaml` on the default branch. Pin its validator and report action to the same release as the selector and import. Use `next-demo` for LPS-demo, `next` for Next.js apps on pnpm with Vitest and `nais/envs/.env.dev`, `gradle-unittest` for syfomotebehov, and `gradle` for the other Gradle services. The `next` build gets `NEXT_PUBLIC_VERSION` set to the validated commit, as in `build-next-app`. Gradle builds with Java 25; set `java-version` on the validator to use the build's version, and `gradle-directory` when the Gradle project is not in the repository root. Use `pnpm` for other pnpm projects and workspaces, and give the build and test commands in `command`, for example `pnpm run lint && pnpm test && pnpm run build`. The validator installs the lockfile first, with lifecycle scripts disabled. Set `gradle-directory` as well when the repository also has a Gradle project; the validator then sets up Java, and `command` builds both. CodeQL then also analyses Java and Kotlin, built with `./gradlew testClasses` in that directory. Keep `checks: write` out of the report job.
   - `ready-for-review`: the workflow converts the pull request to a draft after the push. GitHub requires `contents: write` for this, so a separate job does it without checking out code. CI must listen to `pull_request` type `ready_for_review`. A human presses **Ready for review** to start CI.
   - `empty-commit`: the comment asks a human to push an empty commit to start CI.

   In both cases, CI that deploys pull requests to dev also deploys the branch with the agent's code.

The workflow needs no secrets. It uses `GITHUB_TOKEN` with `copilot-requests: write`, so the organization pays for the AI credits.

## Consumer workflow

Use the shared Opus 5.5 model and the credit limits below. The consumer owns the trigger, runtime, network and build commands. Comments cannot change the model or budget. Everything else comes from [`.github/workflows/shared/dependabot-copilot-fix.md`](../.github/workflows/shared/dependabot-copilot-fix.md).

```markdown
---
name: Dependenator
description: Retter kode og tester i Dependabot-PR-er som automerge v2 har overlatt til et menneske, og pusher rettelsen til PR-branchen.
engine: copilot
model: claude-opus-5.5

on:
  schedule:
    - cron: "8 3,5 * * 1-5"
      timezone: "Europe/Oslo"
  # /dependenator <instruks> i en PR-kommentar. Velgeren sjekker skrivetilgang.
  slash_command:
    name: dependenator
    events: [pull_request_comment]
  workflow_dispatch:
    inputs:
      instruction:
        description: Ekstra instruks fra /dependenator eller en manuell start. Virker bare sammen med pr-number.
        required: false
        type: string
      pr-number:
        description: Nummeret til én Dependabot-PR. Tom verdi velger den eldste PR-en som kvalifiserer, og starter workflowen på nytt for den.
        required: false
        type: string
  # Selvstartet kjøring har actor github-actions[bot] uten repo-rolle.
  # GitHub krever skrivetilgang for workflow_dispatch, så rollesjekken er overflødig.
  roles: all
  reaction: none
  status-comment: false
  permissions:
    actions: write
    checks: read
    contents: read
    pull-requests: write
    statuses: read
  steps:
    - name: Velg Dependabot-PR
      id: select
      uses: navikt/teamesyfo-github-actions-workflows/actions/dependabot-automerge/copilot-fix@<sha> # vX.Y.Z
      with:
        pr-number: ${{ github.event.inputs.pr-number }}
        instruction: ${{ github.event.inputs.instruction }}

if: github.event_name == 'workflow_dispatch' && github.run_attempt == '1' && needs.pre_activation.outputs.pr_number != ''

concurrency:
  # Én kjøring om gangen per repo. queue: max holder alle ventende kjøringer i
  # kø i stedet for å erstatte dem, opptil 100. En /dependenator-instruks går
  # da ikke tapt så lenge køen ikke er full.
  # En kommentar starter bare velgeren og har egen gruppe, så den ikke venter
  # bak en agentkjøring.
  group: dependabot-copilot-fix${{ github.event_name == 'issue_comment' && format('-kommentar-{0}', github.event.comment.id) || '' }}
  cancel-in-progress: false
  queue: max
  job-discriminator: ${{ github.run_id }}

max-ai-credits: 300
max-daily-ai-credits: 1000
max-turns: 80
timeout-minutes: 45

permissions:
  actions: read
  checks: read
  contents: read
  pull-requests: read
  copilot-requests: write

runtimes:
  java:
    version: "25"

network:
  allowed:
    - defaults
    - java
    - github

imports:
  - uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/shared/dependabot-copilot-fix.md@<sha> # vX.Y.Z
    with:
      ci-start: automatic
---

## Bygg og verifiser

- Kjør `./gradlew build` før og etter endringen.
```

For GitHub Packages, give the consumer `packages: read` in `permissions`. The agent starts from trusted configuration at the common ancestor with the PR. Only validated manifests and the exact pnpm lockfile are copied into this checkout before installation. After restoring tracked files, the workflow switches to the validated head. npm still requires a reproducible lockfile. Failed preparation leaves the agent without installed dependencies and must be reported in the assessment. A change to `package.json` by the agent still requires a separate reproducibility check before push.

The selector step must have `id: select`, because the shared jobs read its outputs. Keep `if:` as in the example: the scheduled run only selects, and the agent runs only in the dispatched run. The selector needs `pull-requests: write` under `on.permissions` to comment when a conflict needs a person, `statuses: read` to read commit statuses before a new validation, and `actions: write` to start the workflow and the validation. The shared job `reset_conflicts` declares its own `contents: write` and `pull-requests: write`.

## Update

Upgrade each repository in one pull request.

1. Remove `checks: write` from the validation report job. In `.github/workflows/dependabot-copilot-fix.md`, set the top-level `name` to `Dependenator` and `on.slash_command.name` to `dependenator` without a slash. Update references to the command in comments and input descriptions. Adopt the model and credit limits from the example. Keep `checks: read` under both `on.permissions` and top-level `permissions` so the agent can fetch failed check summaries.
2. Pin the selector and shared import to the same full SHA of a [release](dependabot-automerge.md#releases) that supports the new command. For automatic validation, update the validator and report action to that SHA too.
3. Run `gh aw compile dependabot-copilot-fix`. Review and commit the source, regenerated `.lock.yml` and any changes to `.github/aw/actions-lock.json` together. Once merged, use `/dependenator` in place of `/copilot-fix`.

Keep the workflow filenames, action and import paths, concurrency group and `copilot-fix` label unchanged. The selector dispatches the compiled workflow by filename. Validation checks its path and ID, and existing assessment comments and labels keep their meaning.

## Known limits

- The agent reaches only GitHub, the package registries and the documentation sites in the shared file. A repository can add its own sites under `network.allowed`.
- The agent can only remove dependencies from `package.json` or change the version of existing ones. It cannot change lockfiles, other `package.json` files or other fields. It describes such changes in the comment.
- The agent can change the Nais manifests, for example an access policy that a new major requires. The prompt limits it to what the update requires, in every affected environment, without new external hosts, ingresses or secrets. No technical gate enforces that limit; the reviewer must check it.
- The selector detects a lost fix only in automatic mode, where the analysis comment names the head sent to validation. It reads the fix from the old commits after Dependabot has force-pushed, so GitHub must still serve them.
- Dependabot ignores commands from `github-actions[bot]`. A reset lets Dependabot resolve a conflict in its own commit, but a conflict only in the fix, or a pull request older than 30 days, which Dependabot no longer rebases, needs a person to comment `@dependabot rebase`. A reset of a pull request that someone changed by hand would discard that change, so the selector asks a person instead.
- A successful validation does not replace ordinary PR CI. Runs waiting for approval still need a person.
- The sandbox cannot reach GitHub Packages, so the agent builds against the old `node_modules` after it changes `package.json`. A removed package is still there, so the build does not prove that nothing imports it. The prompt asks the agent to search the repository first. CI runs on the new lockfile.
- If the agent's push succeeds and the subsequent lockfile push fails, the manifest change is on the branch. The CI instruction reports the failure. Retry the failed jobs while the branch is still at that head, or review and update the lockfile manually. The prepared artifact is retained for seven days.
- Every comment in the repository starts a short selector run in its own concurrency group, so it does not wait behind an agent run.
- GitHub keeps at most 100 waiting runs per concurrency group. Further runs are cancelled.
- A human can start CI without reading the diff. CI may then deploy the agent's code to dev.
- The review before the push is advisory. The agent's prompt decides whether to push after it, so a missing or failed review does not stop the push technically. It runs in the same job and with the same model as the agent. It reads the diff and the sources itself, but the agent writes its brief. The workflow does not request a Copilot code review after the push. Such a review gets no upstream sources, so it would repeat a weaker version of the same review.
- gh-aw `plugins:` is experimental, and the compiler warns about it. The plugin is pinned to the commit in `source.sha` of a Grillmester release, because the release tags point to a commit that holds only `marketplace.json`.
