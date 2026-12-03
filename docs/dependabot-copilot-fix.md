# Dependabot Copilot-fix (pilot)

`dependabot-copilot-fix` is a [GitHub Agentic Workflow](https://github.github.com/gh-aw/) that lets Copilot fix the code and tests in a Dependabot pull request that [automerge v2](dependabot-automerge.md) leaves for a human, for example a major update. Copilot pushes one commit to the Dependabot branch. A human reviews the diff, starts CI and approves.

The workflow is a pilot in `syfo-oppfolgingsplan-backend` and `oppfolgingsplan-lps-demo`. See [#299](https://github.com/navikt/teamesyfo-github-actions-workflows/issues/299).

## How it works

1. The schedule runs on weekdays at 06:30 Oslo time. The selector `actions/dependabot-automerge/copilot-fix` checks the open Dependabot pull requests, oldest first, without AI. It starts the workflow again with the number of the first pull request that qualifies. When no pull request qualifies, the agent does not start.
2. A pull request qualifies when CI is red on its head commit, whatever Copilot concluded, or when the newest Copilot review of the same update ends with `**Copilot-fix:** needed`. A review of an earlier Dependabot commit with the same dependencies and versions counts, as in the [Copilot review](dependabot-automerge.md#copilot-review) job.
3. The selector skips a pull request that is a draft, targets another branch, comes from a fork, has commits from others than Dependabot, already has the label `copilot-fix`, or changed while the selector read it.
4. The agent reads the review, the release notes, the code and the end of the log of each failed CI job, fixes what is needed, and builds and tests locally. The workflow fetches the logs with `actions: read` before the agent starts, installs npm dependencies with `packages: read` and `--ignore-scripts` when the repository has `pnpm-lock.yaml`, and provides a writable Gradle home and a copy of the JDK truststore, because the sandbox cannot write to `~/.gradle` and cannot read the JDK's `cacerts` link. The repository decides how in the section «Bygg og verifiser».
5. The agent pushes one commit to the branch. The push stops when the head of the pull request has moved since the selection, when the push changes other files than `src/`, `build.gradle.kts` and `gradle/libs.versions.toml`, or when threat detection finds a problem. The head check runs just before the push, so a commit that arrives between the check and the push is not caught.
6. The pull request gets the label `copilot-fix`, so the next run skips it, and a comment that tells how to start CI. The push uses `GITHUB_TOKEN`, so CI does not start by itself.
7. v2 does not merge the pull request after the push, because it has a commit that is not from Dependabot. A human must approve it.

The selector reads the conclusion from the last non-blank line outside code blocks, in each inline comment by Copilot and in the review body. Different values count as no conclusion, so only red CI can then select the pull request.

## Setup

1. Copy [`docs/templates/dependency-updates.instructions.md`](templates/dependency-updates.instructions.md) to `.github/instructions/dependency-updates.instructions.md`, and add the conclusion line. Under **Summary comment**, add the rule:

   ```markdown
   - End with a conclusion that a workflow reads. Write `needed` when Must change
     names a change that this pull request does not handle, or when Should change
     names a change in this repository. Otherwise write `unknown` when you could
     not read the upstream notes or determine the impact, and `none` when you
     could.
   ```

   Add `**Copilot-fix:** <needed, none or unknown>` as the last line of the summary format.
2. Create the label `copilot-fix`.
3. Install the [gh-aw CLI](https://github.github.com/gh-aw/setup/cli/) and add `.github/workflows/dependabot-copilot-fix.md` from the [example](#consumer-workflow). Pin the selector and the import to the same commit SHA, the commit of a [release](dependabot-automerge.md#releases) of this repository.
4. Run `gh aw compile dependabot-copilot-fix --approve` and commit the `.md`, the `.lock.yml` and `.github/aw/actions-lock.json`. `--approve` is needed the first time, because the compiler asks for approval of new actions.
5. Add `exclude-paths: [".github/workflows/*.lock.yml"]` to the `github-actions` entry in `dependabot.yml`. Otherwise Dependabot can move the selector pin in the `.lock.yml` away from the import. See [Caller workflow](dependabot-automerge.md#caller-workflow).
6. Choose `ci-start`:
   - `ready-for-review`: the workflow converts the pull request to a draft after the push. GitHub requires `contents: write` for this, so a separate job does it without checking out code. CI must listen to `pull_request` type `ready_for_review`. A human presses **Ready for review** to start CI.
   - `empty-commit`: the comment asks a human to push an empty commit to start CI.

   In both cases, CI that deploys pull requests to dev also deploys the branch with the agent's code.

The workflow needs no secrets. It uses `GITHUB_TOKEN` with `copilot-requests: write`, so the organization pays for the AI credits.

## Consumer workflow

The repository keeps the trigger, the limits, the runtime, the network and the build commands. Everything else comes from [`.github/workflows/shared/dependabot-copilot-fix.md`](../.github/workflows/shared/dependabot-copilot-fix.md).

```markdown
---
name: Dependabot Copilot-fiks
description: Retter kode og tester i Dependabot-PR-er som automerge v2 har overlatt til et menneske, og pusher rettelsen til PR-branchen.
engine: copilot
model: claude-opus-5.5

on:
  schedule:
    - cron: "30 6 * * 1-5"
      timezone: "Europe/Oslo"
  workflow_dispatch:
    inputs:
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
    pull-requests: read
  steps:
    - name: Velg Dependabot-PR
      id: select
      uses: navikt/teamesyfo-github-actions-workflows/actions/dependabot-automerge/copilot-fix@<sha> # vX.Y.Z
      with:
        pr-number: ${{ github.event.inputs.pr-number }}

if: github.event_name == 'workflow_dispatch' && github.run_attempt == '1' && needs.pre_activation.outputs.pr_number != ''

concurrency:
  group: dependabot-copilot-fix
  cancel-in-progress: false
  job-discriminator: ${{ github.run_id }}

max-ai-credits: 400
max-daily-ai-credits: 800
max-turns: 80
timeout-minutes: 45

permissions:
  actions: read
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
      ci-start: ready-for-review
---

## Bygg og verifiser

- Kjør `./gradlew build` før og etter endringen.
```

A repository with `pnpm-lock.yaml` also needs `packages: read` in `permissions`, so the workflow can install packages from GitHub Packages before the agent starts.

The selector step must have `id: select`, because the shared jobs read its outputs. Keep `if:` as in the example: the scheduled run only selects, and the agent runs only in the dispatched run.

## Update

The compiled `.lock.yml` pins the selector and the shared file to commit SHAs. A change in this repository reaches a consumer only when the consumer moves both pins to the SHA of a new [release](dependabot-automerge.md#releases), runs `gh aw compile` and merges the result. Use one pull request per repository, as for v2.

## Known limits

- Copilot reviews only what changed since its last review. A review that someone requests again for the same commit refers to the open threads and repeats no summary. The selector reads only the newest review of the update, so it then finds no conclusion.
- A human can start CI without reading the diff. CI may then deploy the agent's code to dev.
