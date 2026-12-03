# Gradle dependency submission

`gradle-dependency-submission.yaml` sender Gradle-avhengighetsgrafen til GitHub, slik at Dependabot lager sikkerhetsvarsler for Maven-biblioteker. Bruk den i repoer som ikke bygger med `jar-app.yaml`, som allerede sender grafen fra `build` på `main`.

Grafen tar bare med `runtimeClasspath`. Gradle-plugins og testavhengigheter gir ikke Dependabot-varsler, men får fortsatt PR-er. Filteret er et regulært uttrykk som må treffe hele navnet, så `testRuntimeClasspath` er ikke med.

## Inputs

| Input                  | Påkrevd | Standard | Beskrivelse                                                                                                                                                    |
| ---------------------- | ------- | -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `java-version`         | Ja      | –        | Java-versjon for `actions/setup-java`, for eksempel `"25"`.                                                                                                    |
| `build-root-directory` | Nei     | `.`      | Mappen Gradle-bygget ligger i, relativt til roten av repoet.                                                                                                   |
| `exclude-projects`     | Nei     | –        | Regulært uttrykk for Gradle-prosjekter som ikke skal med i grafen. Må treffe hele prosjektstien. Included builds har byggets sti, for eksempel `:build-logic`. |

## Krav i consumer-repoet

1. Jobben som kaller workflowen, må gi `contents: write` (Dependency submission API).
2. Bygget må bruke Gradle wrapper. Workflowen validerer alle wrapper-filer i repoet.
3. Avhengighetene må kunne hentes uten innlogging, for eksempel fra Maven Central eller Navs speil. Workflowen sender ikke med credentials til GitHub Packages.

## Flere Gradle-bygg i samme repo

Kall workflowen én gang per bygg, med hver sin `build-root-directory`. Hvert kall sender et eget snapshot. Når bygget ikke ligger i roten, legger workflowen mappen til i job-correlatoren, for eksempel `dependency_submission-submit-apps-lumi-api`. Da erstatter ikke det ene byggets snapshot det andre. Bygget i roten får standardverdien til `gradle/actions`: `<navnet på caller-workflowen>-submit`.

Endrer du navnet på caller-workflowen eller `build-root-directory`, får snapshotet en ny correlator, og det nye snapshotet erstatter ikke det gamle.

## Eksempel

```yaml
name: Dependency submission

on:
  push:
    branches: [main]
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: dependency-submission-${{ github.ref }}
  cancel-in-progress: true

jobs:
  submit:
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/gradle-dependency-submission.yaml@main
    permissions:
      contents: write
    with:
      java-version: "25"
      exclude-projects: ":build-logic"
```

Med to bygg i samme repo:

```yaml
jobs:
  submit-api:
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/gradle-dependency-submission.yaml@main
    permissions:
      contents: write
    with:
      java-version: "25"
      build-root-directory: apps/lumi-api

  submit-proxy:
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/gradle-dependency-submission.yaml@main
    permissions:
      contents: write
    with:
      java-version: "25"
      build-root-directory: apps/lumi-submission-proxy
```
