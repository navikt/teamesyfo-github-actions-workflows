# JVM-workflows

Denne guiden beskriver `jar-app.yaml`, som er den aktive og anbefalte JVM-workflowen i repoet.

`boot-jar-app.yaml` finnes fortsatt av legacy-årsaker, men er ikke beskrevet videre her.

## Aktiv JVM-workflow

Bruk denne workflowen når applikasjonen bygger en `shadowJar`. Workflowen bygger Docker-image, kjører Gradle `check` (tester og lint, for eksempel ktlint), har egen merge-gate og deployer med `nais/deploy/actions/deploy` til `dev-gcp` og `prod-gcp`.

## Inputs

| Input          | Påkrevd | Standard | Beskrivelse                                                       |
| -------------- | ------- | -------- | ----------------------------------------------------------------- |
| `app`          | Ja      | –        | Navn på applikasjonen.                                            |
| `java-version` | Nei     | `19`     | Java-versjon for `actions/setup-java` og `actions/gradle-cached`. |

## Krav i consumer-repoet

1. Opprett en caller-workflow i consumer-repoet som bruker den reusable workflowen med `secrets: inherit`.
2. Ha en `Dockerfile` i rotmappen som passer til artifactet prosjektet bygger.
3. Ha NAIS-manifester i `nais/`:
   - `nais/nais-dev.yaml`
   - `nais/nais-prod.yaml`
4. Prosjektet må bruke Gradle wrapper. `actions/gradle-cached` validerer wrapperen og setter opp Gradle-cache.
5. Hvis prosjektet henter private avhengigheter fra GitHub Packages, bruker workflowene `ORG_GRADLE_PROJECT_githubUser=x-access-token` og `ORG_GRADLE_PROJECT_githubPassword=${{ secrets.GITHUB_TOKEN }}` i build- og test-steg.

## Flyt

Hovedflyten i `jar-app.yaml` ser slik ut:

```mermaid
flowchart TD
    A[analyze<br><i>CodeQL + shadowJar</i>]
    B[test<br><i>Gradle check: test og lint</i>]
    C[build<br><i>Bygg og publiser image</i>]
    A --> D[merge-gate]
    B --> D
    C --> D
    B --> E[deploy-dev<br><i>pull request</i>]
    C --> E
    B --> F[deploy-prod<br><i>main</i>]
    C --> F
```

På `main` sender `build` avhengighetsgrafen for `runtimeClasspath` til GitHub. Gradle-plugins og testavhengigheter gir ikke Dependabot-varsler, men får fortsatt PR-er.

`merge-gate` samler status fra `analyze`, `test` og `build` for branch protection. `deploy-dev` kjører for pull requests som ikke er draft og ikke kommer fra Dependabot, mens `deploy-prod` kjører på `main`.

Hvis den lenkede CodeQL-versjonen avviser Kotlin-versjonen som for ny, kjører `analyze` på nytt med CodeQL nightly. Merge-gaten krever at den nye analysen består. Andre byggefeil utløser ikke fallback.

## Eksempel

```yaml
name: Build and deploy

on:
  pull_request:
  push:
    branches:
      - main

jobs:
  jar-app:
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/jar-app.yaml@<full commit SHA> # vX.Y.Z
    secrets: inherit
    with:
      app: my-jar-app
```
