# Dependabot automerge

This document explains how to use `dependabot-automerge-v2.yaml` from `navikt/teamesyfo-github-actions-workflows`, what the consumer repository must configure, and how to migrate from v1.

The workflow has two jobs. The `automerge` job approves patch and minor updates and adds them to the merge queue. The `review` job asks Copilot to review the other updates, such as major updates, so that a human can decide faster.

v1 is deleted. Both versions use the same GitHub App, and the migrated repositories still use the existing key as a repository secret. The App owner replaces it with a new key in the environments and revokes the old keys. See [Migrate from v1](#migrate-from-v1).

## Quick start

1. Grant the [`teamesyfo-automerge`](https://github.com/apps/teamesyfo-automerge) GitHub App access to the repository.
2. Create the environment `dependabot-automerge` in Settings -> Environments. Under **Deployment branches and tags**, select **Selected branches and tags** and add only the default branch. Do not add required reviewers, a wait timer or a custom deployment protection rule, because the workflow runs on a schedule without a deployment.
3. Test the environment before you add the key. Push a temporary branch with this workflow in `.github/workflows/test-environment.yaml`:

   ```yaml
   name: Test environment
   on: push
   permissions: {}
   jobs:
     test:
       runs-on: ubuntu-latest
       environment:
         name: dependabot-automerge
         deployment: false
       steps:
         - run: echo "This branch can use the environment."
   ```

   Confirm that GitHub rejects the job because of the environment branch rules, then delete the temporary branch. If the job runs, fix the branch rules and repeat the test before storing the key.
4. Store the App key as the **environment secret** `AUTOMERGE_APP_PRIVATE_KEY` after the environment test passes. The App owner gives out the key. Until the [key rotation](#migrate-from-v1), a repository that migrates from v1 skips this step and keeps the existing key in its repository secret.
5. Turn off **Allow GitHub Actions to create and approve pull requests** in Settings -> Actions -> General, unless another workflow needs it. The App approves, not `GITHUB_TOKEN`. The default workflow permissions can stay read-only, because the workflow sets its own permissions.
6. Turn on a merge queue for the default branch, in a ruleset or in branch protection. The workflow merges nothing without one. See [Merge queue](#merge-queue).
7. Add at least one required status check on the default branch, in a ruleset or in branch protection. The check must come from CI that runs on `pull_request` and `merge_group`. The workflow merges nothing until the required checks have passed on the head commit. Do not add the App to a bypass list in any ruleset or branch protection rule, because GitHub must enforce the required checks when the App merges.
8. If updates left open by this workflow require human approval, require a review in the branch rules and check which identities can satisfy it. Repository and organization settings must prevent another automated reviewer from satisfying that requirement.
9. Make sure that Copilot code review is available in the repository, and that a Copilot review never counts as an approval. In Settings -> Copilot -> Code review, under **Approvals**, turn off **Allow Copilot to approve pull requests**. An organization owner must check that **Count Copilot approvals toward merge requirements** in the organization settings does not enable Copilot approvals for the repository. The API cannot read these settings, so the workflow cannot check them. On the same page, set **Review effort level** to **Balanced**. In the pilot, Balanced found the same problems as **Max** for about one sixth of the AI credits. GitHub keeps the effort level of a pull request from its first review request. See [Copilot review](#copilot-review).
10. Make sure the repository is in [`.github/shared-files.yaml`](../.github/shared-files.yaml), so that it gets the [review instructions](#copilot-review) from the managed rollout. A repository outside the manifest copies them itself.
11. After the [pilot](#verify-the-pilot) passes, add or enable the [caller workflow](#caller-workflow) on the default branch. The caller in this workflow repository is enabled by setting the repository variable `DEPENDABOT_AUTOMERGE_ENABLED=true`.

## Policy

The same rule decides which updates the `automerge` job merges and which updates the `review` job sends to Copilot.

| Update | Automerged? | Notes |
| --- | --- | --- |
| Patch or minor update, in every ecosystem | ✅ Yes, through the merge queue | Every update in a grouped PR must be automergeable |
| GitHub action pinned to a commit that moves to a new commit | ✅ Yes, through the merge queue | Dependabot gives no update type for such an update. The pull request may change only workflows and action manifests |
| Major update, also of GitHub Actions | ❌ No | Copilot review, then a human decides |
| Update of `navikt/teamesyfo-github-actions-workflows` or `navikt/dependenator` | ❌ No | A human reviews the code that can use the App key |
| Changes to `.github/workflows/*.lock.yml` or `*.lock.yaml`, including renames | ❌ No | Regenerate the workflow from its source and review the result |
| Update without valid Dependabot metadata in the commit | ❌ No | Copilot review, then a human decides |

The update types come from the metadata block that Dependabot adds to its commit message. Every entry in the block must have a name and a version that are not empty or `null`, and no field may occur twice in an entry. Otherwise the update is left for a human. A major update of a GitHub action can change its inputs, outputs or permissions, so the policy treats it as any other major update.

When a workflow pins an action to a commit, Dependabot can move the pin to a newer commit and gives no update type. Dependabot moves a commit pin only when the repository of the action has semver tags. If the pinned commit has a version tag, as with `@<full sha> # vX.Y.Z`, Dependabot moves the pin to the commit of the newest tag and updates the comment. If the pinned commit has no tag, as with `# main`, Dependabot moves the pin to the head of the branch that contains the commit. Without semver tags, Dependabot leaves the pin alone. The policy automerges such an update only in the `github_actions` ecosystem and only when the new version is a full commit SHA. The workflow reads the ecosystem from the branch name `dependabot/<ecosystem>/...`. A repository can change the branch name in `dependabot.yml`, so the workflow accepts `github_actions` only when every file that the pull request changes is a workflow in `.github/workflows/` or a file named `action.yml` or `action.yaml`. Otherwise the update is left for a human. [Dependabot branch names](https://docs.github.com/en/code-security/dependabot/working-with-dependabot/dependabot-options-reference#pull-request-branch-name) The change between the two commits can be of any size. Dependabot delays version updates by 3 days by default, so do not set a shorter [cooldown](https://docs.github.com/en/code-security/dependabot/working-with-dependabot/dependabot-options-reference#cooldown-) in `dependabot.yml`. A missing update type in any other ecosystem leaves the update for a human.

This repository has semver tags from `v1.0.0`, so pin it as `@<full sha> # vX.Y.Z`. See [Releases](#releases).

## When the workflow approves and merges

The `automerge` job runs only on the schedule or on a manual run on the default branch. It has two steps.

**1. Find the pull requests that are ready (`GITHUB_TOKEN`).** The workflow checks every open Dependabot pull request. A pull request is ready to merge only when all of these conditions are true:

- `dependabot[bot]` opened it from a `dependabot/` branch in the same repository.
- It targets the default branch.
- It follows the [policy](#policy) and is not a draft.
- It has exactly one commit. The commit matches the head SHA, has `dependabot[bot]` as author and `web-flow` as committer, and carries a verified signature. GitHub's latest repository activity for the exact head ref must record a branch creation, push or force push by Dependabot with that SHA as its result. A missing or mismatched record prevents approval.
- No reviewer's latest review requests changes.
- GitHub reports no merge conflict.
- At least one required status check has reported on the head commit, and every required check that has reported has succeeded, been skipped or concluded neutral. The rulesets and branch protection of the repository decide which checks are required.
- On the head commit, no check run, commit status or workflow run has failed, been cancelled or timed out, none is still running, and at least one has succeeded. Skipped and neutral checks do not count as successful. A cancelled workflow run stops counting when the same workflow has started a newer run for the same event and branch, for example after the pull request was reopened. A newer run does not replace a run that failed or timed out. That run blocks until someone re-runs it and it succeeds.
- The default branch has a merge queue. The pull request is not in the queue, and its head commit has never been in the queue. See [Merge queue](#merge-queue).
- The merge window is open. Scheduled runs pause on Saturdays, Sundays, 1 May, 17 May and from 24 December to 1 January (Europe/Oslo). Setting `nightly: true` also limits scheduled approvals and new merge queue entries to 02:00–06:59 Oslo time. The default is `false`. A manual run (`workflow_dispatch`) ignores the merge window.

This step never approves. It dismisses approvals from the App of commits that are no longer the head. It also dismisses every approval from the App on a pull request that no longer targets the default branch, and then skips that pull request. If it cannot dismiss such an approval, it skips the pull request.

**2. Approve and add to the merge queue (the App).** When at least one pull request is ready, the workflow creates a short-lived token for the GitHub App. For each pull request, it:

1. Reads the current pull request, reviews, checks, queue history, commits and head-branch activity again. Scheduled runs check the current Oslo time for each candidate before approval and again before requesting a queue entry.
2. Approves exactly the head commit as `teamesyfo-automerge[bot]`, reusing an existing App approval of that SHA if present.
3. Adds the pull request to the merge queue with `expectedHeadOid`, so GitHub rejects it if the head has changed. GitHub merges the pull request when the checks in the queue pass.

If the workflow cannot add the pull request to the queue after approval, it tries to dismiss the App approvals it used for that SHA, including any reused approvals. A failed dismissal leaves the approval in place and the job logs its review ID. See [Troubleshooting](#troubleshooting).

## Copilot review

The `review` job runs on the same triggers as the `automerge` job. It uses only `GITHUB_TOKEN` with `contents: read` and `pull-requests: write`. It needs neither the environment nor the App key, and it never approves.

Set the input `copilot-review: false` to turn the job off. A review that `github-actions[bot]` requests gets no GitHub MCP tools and no web search, so it cannot read the upstream release notes. A repository that runs [dependabot-copilot-fix](dependabot-copilot-fix.md) gets a better analysis from that workflow, and should turn the review off:

```yaml
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/dependabot-automerge-v2.yaml@<full commit SHA> # vX.Y.Z
    with:
      copilot-review: false
```

The job checks every open Dependabot pull request that targets the default branch and is not a draft. It reads the update types from the latest commit by Dependabot in the pull request, and applies the [policy](#policy). A commit that a person pushes on top therefore does not change the result, with one exception: the files of the whole pull request confirm a GitHub Actions update, so a commit on top that changes other files sends a GitHub Actions commit update to review. When the policy does not allow automerge, the job requests a review from Copilot of the head commit. It does not request a review when:

- the policy allows automerge, also when the `automerge` job cannot merge the pull request for another reason, for example because a person has pushed a commit;
- a review request to Copilot is already pending;
- Copilot has already reviewed the head commit;
- the head commit is by Dependabot, and Copilot has already reviewed an earlier commit by Dependabot with the same dependencies and versions, for example before `@dependabot rebase`.

The job ignores the merge window, because a review request changes no code. If a request fails, the job logs a warning, continues with the next pull request and fails at the end. This happens on every run until the cause is fixed, for example when Copilot code review is not available in the repository.

Copilot code review takes no instructions with the request. Copilot learns how to review dependency updates from `.github/instructions/dependency-updates.instructions.md` in the repository. The file is managed from [`docs/templates/dependency-updates.instructions.md`](templates/dependency-updates.instructions.md): a weekly check reports repositories where it differs, and a manual rollout opens pull requests with the template. Do not edit the copy; see [docs/shared-files.md](shared-files.md). A repository that is not in [`.github/shared-files.yaml`](../.github/shared-files.yaml) gets neither the check nor the rollout: add it there, or copy the template yourself. The instructions ask Copilot to read the release notes and migration guides of the new versions, to find the affected code in the repository, and to comment only. Copilot reads the instructions from the head branch of the pull request, not from the default branch. An open Dependabot pull request therefore gets new or changed instructions only after Dependabot rebases it, and the job does not request a new review of an update that Copilot has already reviewed. To review such an update with the new instructions, request the review manually after the rebase. [Path-specific instructions](https://docs.github.com/en/copilot/how-tos/copilot-on-github/customize-copilot/add-custom-instructions/add-repository-instructions)

Known limitations:

- Copilot reviews each update once. A rebase by Dependabot gives no new review, so Copilot does not see changes on the default branch that come after its review. Copilot reviews again when Dependabot moves the update to another version, or when a person pushes a commit on top. If GitHub no longer has the reviewed commit, the next run requests a new review.
- If a person removes the review request before Copilot has reviewed the head commit, the next run requests the review again.
- If Copilot finishes without a review, the next run requests the review again.
- Copilot code review skips some files, for example `build.gradle`, `build.gradle.kts`, `package-lock.json`, `yarn.lock` and files that end in `.lock`. Copilot gives up only when every changed file is excluded. A Gradle update that changes only `build.gradle.kts` therefore gets no review. Copilot answers that it could not review any files, and a human must assess the update without its help. Copilot reviews a version catalog in `gradle/libs.versions.toml`, also when the pull request changes only the catalog. Put all versions that Dependabot updates in a version catalog, also plugin versions. Versions that stay in `build.gradle.kts` get no review. [Files excluded from Copilot code review](https://docs.github.com/en/copilot/reference/review-excluded-files)

## Caller workflow

Create `.github/workflows/dependabot-automerge.yaml` on the default branch:

```yaml
name: Dependabot automerge

on:
  schedule:
    # Every 30 minutes on weekdays during the overnight merge window in Oslo.
    - cron: "3,33 2-6 * * 1-5"
      timezone: "Europe/Oslo"
  workflow_dispatch:

permissions: {}

jobs:
  automerge:
    permissions:
      actions: read
      checks: read
      contents: read
      pull-requests: write
      statuses: read
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/dependabot-automerge-v2.yaml@<full commit SHA> # vX.Y.Z
    with:
      nightly: true
    secrets:
      AUTOMERGE_APP_PRIVATE_KEY: ${{ secrets.AUTOMERGE_APP_PRIVATE_KEY }}
```

- Pin the workflow to the full commit SHA of a [release](#releases), with the version as a comment. The workflow uses the App key, so a change on `main` in this repository should not reach your repository before you update the pin. Dependabot proposes the next release as a new pin, but v2 never automerges it.
- If `dependabot.yml` groups GitHub Actions updates, exclude both workflow repositories from the group. Otherwise the new pin lands in the same pull request as other action updates, and v2 automerges none of them:

  ```yaml
  groups:
    actions:
      patterns:
        - "*"
      exclude-patterns:
        - "navikt/teamesyfo-github-actions-workflows*"
        - "navikt/dependenator*"
  ```
- Set an explicit weekday time in `Europe/Oslo` for each package ecosystem in `dependabot.yml`. Nightly consumers stagger these checks between 01:11 and 01:47. A patch or minor that entered the queue before 07:00 can finish its required checks and merge later.
- Add `exclude-paths` to the `github-actions` entry in `dependabot.yml`, so Dependabot does not change the compiled [gh-aw](dependabot-copilot-fix.md) lock files:

  ```yaml
  - package-ecosystem: github-actions
    directory: "/"
    exclude-paths:
      - ".github/workflows/*.lock.yml"
  ```

  A lock file such as `dependabot-copilot-fix.lock.yml` pins the selector and the imported `shared/dependabot-copilot-fix.md@<sha>` to the same SHA. Only `gh aw compile` may move them. If Dependabot moves the selector, the two pins point to different commits. This setting has not been tested in a live repository yet.
- The caller runs both jobs. The permissions above cover both.
- Add the caller only after you have created and tested the environment (steps 2–3 in the [quick start](#quick-start)). If the environment does not exist when the workflow runs, GitHub creates it without protection rules.
- The caller must pass the secret by name. Until the [key rotation](#migrate-from-v1), the workflow gets the existing key from the repository secret. After the rotation, the secret exists only in the environment, and the environment secret takes precedence over the secret that the caller passes.
- Scheduled workflows run only on the default branch. In a public repository, GitHub disables scheduled workflows after 60 days without activity. Enable the workflow again in the Actions tab if that happens.

## Releases

This repository has semver tags from `v1.0.0`. Callers pin `@<full commit SHA> # vX.Y.Z`, and Dependabot proposes the next release.

To make a new release, run the workflow [Release](../.github/workflows/release.yaml) on `main` with the version, for example `v1.1.0`. The workflow accepts only `vX.Y.Z` without leading zeros or suffix, refuses a tag that already exists, and creates the tag and a GitHub release on the current commit on `main`.

Each consumer then gets one Dependabot pull request that moves the pin. v2 never automerges an update of this repository, so the job requests a review from Copilot, and a human decides. See [Policy](#policy).

## Merge queue

The workflow merges only through a merge queue on the default branch. The required CI workflow must also run on `merge_group`:

```yaml
on:
  pull_request:
  merge_group:
    types: [checks_requested]
```

The App token is needed for the queue, because `GITHUB_TOKEN` cannot add pull requests to a merge queue, and changes from `GITHUB_TOKEN` do not trigger new workflow runs.

GitHub removes a pull request from the queue when the checks in the queue fail or when someone removes it. The checks on the head commit can still be green. The workflow therefore does not add the same commit to the queue again. It waits until the head commit changes, for example after you comment `@dependabot rebase`. You can also add the pull request to the queue by hand. The workflow follows the head commit through the force pushes in the timeline of the pull request, so a commit that has been in the queue cannot return with a force push either. GitHub does not document whether a push removes a pull request from the queue. A commit that is force-pushed while the timeline still shows the pull request in the queue therefore also counts as having been in the queue. A commit that the timeline shows removed from the queue counts as having been in the queue, even when the timeline does not show the addition. The workflow checks this again just before it adds the pull request to the queue. The workflow does not merge the pull request if the timeline has more than 100 merge queue and force-push events, if GitHub does not tell which commit was added to the queue, or if someone has pushed without force after an addition and the workflow therefore cannot tell which commit was added.

One case is not covered, because the timeline does not show the head before the first force push. Suppose someone pushes without force after the pull request was added to the queue and before the first force push, and later force-pushes the added commit back. Then the workflow can add that commit to the queue again. This requires write access to the repository, which also allows adding the pull request to the queue by hand.

The last check and the addition to the queue are two separate requests. GitHub can only make the addition depend on the head commit, not on the queue history. If someone adds the pull request to the queue and it is removed again between the two requests, while the head commit stays the same, the workflow adds the same commit to the queue once more. The queue checks then run again, so the required checks still apply. The cost is an extra run of the queue checks, or that a manual removal is undone once.

Without a merge queue, the workflow merges nothing. The job log then shows `not ready: the default branch has no merge queue; merge the PR by hand`. The workflow has no direct merge, so GitHub tests every update on top of the latest default branch before it merges.

GitHub Actions updates change files in `.github/workflows/`. The [pilot](#verify-the-pilot) verified that the App can add such a pull request to the queue without the `workflows` permission.

## Migrate from v1

Migrate one repository at a time. All Team eSyfo repositories have migrated, and `dependabot-automerge.yaml` (v1) is deleted. Only step 3, the key rotation, remains. A caller that still uses v1 fails until it changes to v2 as in step 2.

v2 merges fewer updates than v1. v1 automerges every GitHub Actions update, also major updates, and merges without a merge queue. v2 merges only patch and minor updates and actions that move to a new commit, only through a merge queue, and asks Copilot to review the rest.

Both versions use the same App, and every private key of the App can create tokens for all its installations. The migration therefore keeps the existing key, which every repository already has as a repository secret. The App owner replaces it in one step at the end. Until then, any workflow on any branch in these repositories can read the key, so a person with write access to one repository can approve and merge pull requests in every repository where the App is installed. This is the same risk as with v1. The v2 protection of the key, which limits it to the default branch, applies only after the key rotation. Keep the migration short for this reason. In this guide, the App owner is an owner of the `navikt` organization or a person who is App manager for the App. Other members cannot see the App settings, so they cannot create or revoke keys. [GitHub App managers](https://docs.github.com/en/organizations/managing-programmatic-access-to-your-organization/adding-and-removing-github-app-managers-in-your-organization) [GitHub App private keys](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/managing-private-keys-for-github-apps)

1. **Run the pilot.** Run the [pilot](#verify-the-pilot) in a test repository with the existing key. Do not migrate other repositories before the pilot passes.
2. **Migrate each repository.** In each repository:
   1. Do steps 2, 3 and 5–10 in the [quick start](#quick-start). Skip step 4, and keep the repository secret `AUTOMERGE_APP_PRIVATE_KEY` with the existing key.
   2. Delete the Dependabot secret `AUTOMERGE_APP_PRIVATE_KEY`. Without it, new v1 runs stop before they approve anything. v2 runs on a schedule or by hand, and then GitHub gives it the repository secret, not the Dependabot secret.
   3. Wait until no run of the v1 caller is queued or in progress, because a run that started before you deleted the secret can still approve and enable auto-merge. This command must print `0`:

      ```bash
      gh run list --workflow <v1 caller file> --limit 100 --json status --jq '[.[] | select(.status != "completed")] | length'
      ```

   4. On open Dependabot pull requests, turn off the auto-merge that v1 enabled, and dismiss the approvals from `github-actions[bot]`. Do this before you add the v2 caller. v2 dismisses only approvals from the App, so an old approval from v1 still counts as the required review, also for a later commit. The script skips and reports a pull request that v1 has already added to the merge queue. Run it from a clone of the repository, as a user who can dismiss reviews:

      ```bash
      queued=0
      for number in $(gh pr list --author app/dependabot --state open --limit 200 --json number --jq '.[].number'); do
        if [ "$(gh pr view "$number" --json autoMergeRequest --jq '.autoMergeRequest != null')" = true ]; then
          gh pr merge --disable-auto "$number"
        fi
        if [ "$(gh api graphql -F owner='{owner}' -F repo='{repo}' -F number="$number" \
          -f query='query($owner: String!, $repo: String!, $number: Int!) {
            repository(owner: $owner, name: $repo) { pullRequest(number: $number) { isInMergeQueue } } }' \
          --jq '.data.repository.pullRequest.isInMergeQueue')" = true ]; then
          echo "#$number is in the merge queue"
          queued=$((queued + 1))
          continue
        fi
        for id in $(gh api --paginate "repos/{owner}/{repo}/pulls/$number/reviews" \
          --jq '.[] | select(.user.login == "github-actions[bot]" and .state == "APPROVED") | .id'); do
          gh api -X PUT "repos/{owner}/{repo}/pulls/$number/reviews/$id/dismissals" \
            -f message="Replaced by Dependabot automerge v2." -f event=DISMISS
        done
      done
      echo "$queued pull request(s) in the merge queue"
      ```

      v1 has already approved a pull request that is in the merge queue. Let the queue merge it, or remove it from the queue on the pull request page. Then run the script again, until it reports `0 pull request(s) in the merge queue`. v2 does not add a commit to the queue again after the queue has removed it, so comment `@dependabot rebase` on a pull request that you removed.
   5. Replace the caller workflow with the [v2 caller](#caller-workflow). Remove the `pull_request` trigger.
   6. Start the workflow manually on the default branch once, and read the job log.
3. **Rotate the key.** When no repository uses v1, the App owner creates a new private key for the App in the GitHub App settings. Then, for each repository, store the new key as the environment secret and delete the repository secret. The script stores the key only when the environment allows nothing but the default branch: **Selected branches and tags** with a single branch rule that is exactly the name of the default branch. Run it as a user who can manage secrets in the repositories:

   ```bash
   key_file=<path to the new key>.pem
   failed=
   for repo in navikt/<repository> navikt/<another repository>; do
     environment="repos/$repo/environments/dependabot-automerge"
     branch=$(gh api "repos/$repo" --jq .default_branch) &&
       rules=$(gh api "$environment" --jq '.deployment_branch_policy | "\(.protected_branches) \(.custom_branch_policies)"') &&
       policies=$(gh api "$environment/deployment-branch-policies" --jq '[.branch_policies[] | "\(.type):\(.name)"] | join(",")') ||
       { failed="$failed $repo"; continue; }
     if [ "$rules" != "false true" ] || [ "$policies" != "branch:$branch" ]; then
       echo "$repo: the environment must allow only the branch $branch"
       failed="$failed $repo"
       continue
     fi
     gh secret set AUTOMERGE_APP_PRIVATE_KEY --repo "$repo" --env dependabot-automerge < "$key_file" &&
       gh secret delete AUTOMERGE_APP_PRIVATE_KEY --repo "$repo" ||
       failed="$failed $repo"
   done
   [ -z "$failed" ] && echo "All repositories updated" || echo "Failed:$failed"
   ```

   Fix each repository that failed, and run the script again for those repositories only. Continue when every repository is updated.

   Then confirm that the new key works. Wait for a run that has a pull request ready to merge, or start the workflow by hand when one is ready. The job log must show `requesting merge queue entry for commit <sha> as teamesyfo-automerge[bot]`. A run without a ready pull request does not create an App token, so it does not test the key. Then the App owner revokes every other key of the App, and deletes the local copy of the new key. Check that no Dependabot, repository or organization secret still contains an old key. Tokens that an old key has already created stay valid for up to one hour. [Installation access tokens](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-an-installation-access-token-for-a-github-app) [Deployment branch policies](https://docs.github.com/en/rest/deployments/branch-policies#list-deployment-branch-policies)

## Verify the pilot

Use a test repository with the App installed, the environment from steps 2–3 in the [quick start](#quick-start), the existing key in the repository secret `AUTOMERGE_APP_PRIVATE_KEY`, a protected default branch with a merge queue, and Copilot code review set up as in step 9 of the [quick start](#quick-start). Install the pinned [caller](#caller-workflow) there with just the `workflow_dispatch` trigger. A manual run evaluates every open Dependabot pull request, so keep only the pull requests for the current part of the test open. Keep links to the runs and the pull requests with the rollout record.

**Merge queue.** Use a single eligible patch or minor update, with no existing App approval of its head.

1. Require a real CI check that runs on `pull_request` and `merge_group`, and wait for it to pass on the PR head. Record the SHA. Add a second required check with a name that no workflow reports. Confirm that the App has no ruleset or branch protection bypass.
2. Run the caller on the default branch. Confirm that the find step reports `ready to merge commit <sha>` using the job's `GITHUB_TOKEN`. This also shows that `GITHUB_TOKEN` can read the branch activity and the merge queue setting. Confirm that the PR shows a review by `teamesyfo-automerge[bot]` on that SHA, and that the job log shows `requesting merge queue entry for commit <sha> as teamesyfo-automerge[bot]`. GitHub must not merge the pull request. In Team eSyfo's pilot, GitHub refused the entry, the job dismissed the new approval and logged `not merged: ... Required status check "<name>" is expected`, and the job still succeeded. If the queue instead removes the pull request because the extra check never reports, the step also passes. Record which. A skipped candidate, an earlier lookup failure or an unexplained denial leaves the result inconclusive.
3. Remove only the extra required check. If the queue removed the pull request, comment `@dependabot rebase` and wait for green checks on the new head commit, because the workflow does not add the same commit to the queue again. Run the caller again. Confirm `added commit <sha> to the merge queue` in the job log, and follow the entry through the queue checks to the merged PR on the default branch.
4. Repeat step 3 with a GitHub Actions update that the policy automerges, for example an action that moves to a new commit. This verifies that the App can add a pull request that changes `.github/workflows/` to the queue.

**Copilot review.** Use two major updates: one that needs no code change, and one with a breaking change that affects the repository.

1. Run the caller. Confirm that the `review` job logs `requested a Copilot review of commit <sha>` for both pull requests, and that Copilot posts a review with the state *Commented* on each head commit. Confirm that the reviews do not satisfy a required review. If the repository has the review instructions, confirm that the review of the second pull request names the breaking change and the affected code.
2. Run the caller again. Confirm that the log shows `no Copilot review requested` for both pull requests, and that no new request appears.
3. Comment `@dependabot rebase` on one of the pull requests. When the new head commit is there, run the caller. Confirm that the log shows `no Copilot review requested: Copilot has reviewed the same update in commit <sha>`, and that no new request appears.
4. Check in the organization's Copilot usage which account the reviews were billed to.

## Security model and remaining risks

- The job that holds the App key never checks out or runs pull request code. The job runs only on the schedule or on a manual run on the default branch. After the [key rotation](#migrate-from-v1), the key is only available to the default branch, through the environment.
- The first step of the `automerge` job and the whole `review` job use only `GITHUB_TOKEN` and never approve. The workflow creates the App token only when at least one pull request is ready.
- The approval and the queue entry are bound to the head commit that the workflow checked, and the workflow checks every condition again just before it approves.
- Only an untouched, verified Dependabot commit that GitHub's branch activity shows Dependabot pushed can be automerged, and only after the required checks of the repository have passed.
- The App approves, not `GITHUB_TOKEN`. With **Allow GitHub Actions to create and approve pull requests** turned off, a workflow on another branch cannot use `GITHUB_TOKEN` to approve a pull request. The App approval counts as the required review, but not as a code owner review.
- A Copilot review is input for a human. With Copilot approvals turned off, it cannot satisfy a required review.

Remaining risks:

- A malicious version of a dependency that passes CI is still merged. CI, required checks and the default Dependabot cooldown of 3 days reduce this risk.
- If Copilot approvals are turned on in the repository or the organization, a Copilot approval can satisfy the required review of an update that the policy left for a human. The workflow cannot read these settings. Check them in every repository, see step 9 in the [quick start](#quick-start).
- Copilot reads release notes and other text that the maintainers of a dependency control. Such text can try to steer the review. The review instructions tell Copilot not to follow it, and a human still decides.
- Anyone who can change workflows on a trusted default branch or change its environment protections can gain access to the App key. Consumers holding a key for this App therefore share trust across its installations, even after the key rotation.
- Until the key rotation, the existing key is a repository secret in every repository that uses the App. Anyone who can push a workflow to a branch in one of these repositories can read the key, and approve and merge pull requests in every repository where the App is installed. Copies of the key outside GitHub stay valid until the App owner revokes it. See [Migrate from v1](#migrate-from-v1).
- If someone pushes to a pull request that the App has approved, the App approval of the old commit still counts until the next run dismisses it. During that time, a human can merge the new commit without a new approval. The same applies when someone changes the base branch of a pull request that the App has approved. If the workflow cannot dismiss the approval, it skips the pull request, and the approval stays until someone dismisses it. **Dismiss stale pull request approvals when new commits are pushed** closes this gap for pushes, but then every push to any pull request needs a new approval. No setting closes the gap for a changed base branch.
- If only some people may dismiss reviews in the repository, `GITHUB_TOKEN` may not be allowed to dismiss approvals. Then the workflow skips pull requests with an App approval of an old commit, and a person must dismiss the approval.
- A required check appears on a commit only after it reports. The App relies on GitHub to enforce outstanding required checks when it adds the pull request to the queue. The [pilot](#verify-the-pilot) verified that GitHub refuses the entry while a required check has not reported. This holds only when the App has no bypass, so verify that in each repository.
- The queue entry binds to the head commit, but GitHub cannot bind it to the base branch. The workflow checks the base branch just before it approves and again just before it adds the pull request to the queue. Someone who changes the base branch in the short time between that check and the queue entry can make the App add the pull request to the merge queue of another branch. Changing the base branch requires write access to the repository.
- The workflow reads which checks are required, and whether the default branch has a merge queue, with `GITHUB_TOKEN`. The [pilot](#verify-the-pilot) verified this. If the lookup does not work in a repository, the workflow merges nothing. The log then shows `not ready: no required check has reported`, or, if the lookup fails, `evaluation failed: ...` in the first step or `not merged: ...` in the second step.
- The workflow reads the branch activity with `GITHUB_TOKEN`. GitHub records `dependabot[bot]` as the actor when Dependabot creates or force-pushes a branch, and the [pilot](#verify-the-pilot) verified that `GITHUB_TOKEN` with `contents: read` can read the activity. Team eSyfo has not verified how long GitHub keeps it. If the lookup fails, the workflow merges nothing, and the log shows `evaluation failed: ...` or `not ready: the latest branch activity does not confirm that Dependabot set the PR head`.

## Troubleshooting

The job log records each evaluated pull request and its outcome, including `PR #12: not ready: <reason>` and `PR #12: not merged: <reason>`. The log of the `review` job shows `PR #12: requested a Copilot review of commit <sha>` or `PR #12: no Copilot review requested: <reason>`.

| Message or symptom | What to do |
| --- | --- |
| The workflow never runs | Check that the caller workflow is on the default branch, and that GitHub has not disabled the schedule. |
| The job waits for or is rejected by the environment | Check that the environment allows the default branch, and that it has no required reviewers, wait timer or custom deployment protection rule. |
| `The secret AUTOMERGE_APP_PRIVATE_KEY is empty` | Before the key rotation, check the repository secret `AUTOMERGE_APP_PRIVATE_KEY`. After the rotation, add the key as an environment secret in `dependabot-automerge`. |
| `The App token belongs to "...", but the workflow expects teamesyfo-automerge[bot].` | Check that the configured App, its current slug and its key all belong to `teamesyfo-automerge`. |
| `The merge window is closed. This run merges no pull requests.` or `not ready: the merge window is closed` | Wait for the merge window, or start the workflow manually. |
| `not ready: no required check has reported` | Add a required status check on the default branch, and make sure that CI runs on `pull_request`. See [Security model](#security-model-and-remaining-risks) if the repository already has one. |
| `not ready: required check "..." is failure` | Fix the build, or run the check again. |
| `not ready: no check has succeeded` | Add CI that runs on `pull_request`. |
| `not ready: check "..." concluded cancelled` | Run the check again. |
| `not ready: GitHub has not computed mergeability yet` | Wait for the next run. |
| `not ready: the PR does not target the default branch` | The workflow merges only pull requests to the default branch, and it has dismissed its own approvals on this pull request. Someone has changed the base branch, or `dependabot.yml` sets `target-branch`. Change the base branch back, or review the pull request manually. |
| `not ready: the PR is already in the merge queue` | Wait for the merge queue. |
| `not ready: the default branch has no merge queue; merge the PR by hand` | Turn on a merge queue for the default branch, see [Merge queue](#merge-queue). Until then, merge the pull request by hand. |
| `not ready: the head commit was removed from the merge queue; ...` | Find out why GitHub or a person removed the pull request from the queue. Then comment `@dependabot rebase`, or add the pull request to the queue by hand. |
| `not ready: the PR has more than 100 merge queue and force-push events; ...` or `not ready: GitHub does not tell which commit was added to the merge queue; ...` | The workflow cannot tell whether the head commit has been in the queue. Review the pull request, and add it to the queue by hand. |
| `not ready: the PR has 2 commits, expected 1` or `... the committer is not GitHub` | Check the commits and review the pull request manually, or comment `@dependabot recreate`. |
| `not ready: the latest branch activity does not confirm that Dependabot set the PR head` | Check the latest repository activity for the PR head branch. The ref, resulting SHA and actor must match. Review manually if GitHub cannot confirm the update. |
| `could not dismiss approval <id>` | Check the review ID on the PR. It can be an old approval, an approval on a retargeted PR, or an approval used for a failed merge attempt. Dismiss it manually and check who has permission to dismiss reviews. |
| `evaluation failed: ...` | Read the error. It can come from a failed lookup of the pull request or its checks. The next run tries again. |
| `not merged: ... Required status check "..." is expected` | A required check has not reported on the head commit, so GitHub refused the queue entry, and the workflow has dismissed its approval. Check that CI reports the check on `pull_request`. The next run tries again. |
| `not merged: ...` | Check that the App has access to the repository and that the default branch has a merge queue, and see [Merge queue](#merge-queue). A failed lookup of the required checks also gives this message. The next run tries again. |
| `could not request a Copilot review: ...` or `Could not request a Copilot review on 1 pull request(s).` | Check that Copilot code review is available in the repository. The next run tries again. |
| `Skipped an invalid candidate: ...` | This is an error in the workflow. Tell Team eSyfo. |
