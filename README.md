# Team eSyfo reusable GitHub Actions workflows

Dette repoet samler reusable workflows og composite actions for Team eSyfo sine GitHub-repoer. README-en er en kort inngangsside. Detaljerte oppsettguider ligger i [docs/](docs/).

## Reusable workflows for consumer-repoer

| Workflow-fil                                  | Kort beskrivelse                                                                                                              | Mer dokumentasjon                                            |
| --------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------ |
| `.github/workflows/next-app-v2.yaml`          | Next.js-workflow med `pnpm`, `actions/setup-pnpm`, `actions/build-next-app`, merge-gate og sperrer mot publisering og deploy fra merge queue. | [docs/next-app.md](docs/next-app.md)                         |
| `.github/workflows/jar-app.yaml`              | JVM-workflow for `shadowJar`-baserte apper i GCP.                                                                             | [docs/jvm-app.md](docs/jvm-app.md)                           |
| `.github/workflows/gradle-dependency-submission.yaml` | Sender Gradle-avhengighetsgrafen for `runtimeClasspath` til GitHub, slik at Dependabot varsler om sårbare Maven-biblioteker. For repoer som ikke bruker `jar-app.yaml`. | [docs/gradle-dependency-submission.md](docs/gradle-dependency-submission.md) |
| `.github/workflows/gradle-constraint-check.yaml` | Opt-in. Finner Gradle-constraints, for eksempel sikkerhetsgulv for LZ4 og Snappy, som ikke lenger endrer hvilken versjon Gradle velger, og holder ett issue oppdatert. | [docs/gradle-constraint-check.md](docs/gradle-constraint-check.md) |
| `.github/workflows/next-app.yaml`             | **Legacy!** Next.js-workflow med `npm`, `actions/npm-cached` og `actions/next-to-docker`. **New apps shall not use npm!**     | [docs/next-app.md](docs/next-app.md)                         |
| `.github/workflows/boot-jar-app.yaml`         | **Legacy!** JVM-workflow for `bootJar`-baserte apper i GCP.                                                                   | [docs/jvm-app.md](docs/jvm-app.md)                           |

## Composite actions

| Action                       | Kort beskrivelse                                                                                              |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `actions/build-next-app`     | Setter opp `pnpm`, bygger Next.js-appen, laster opp statiske filer til CDN og bygger Docker-image.            |
| `actions/jar-to-docker`      | Bygger `shadowJar` og bygger Docker-image.                                                                    |
| `actions/setup-pnpm`         | Setter opp Node.js, `pnpm` og installerer avhengigheter med cache.                                            |
| `actions/gradle-cached`      | Setter opp Java og Gradle, validerer wrapper og bruker Gradle-cache.                                          |
| `actions/codeql-kotlin-build` | Bygger Kotlin-kode med valgt CodeQL-bundle og kan velge nattversjonen når den stabile ikke støtter Kotlin-versjonen. |
| `actions/gradle-constraint-check` | Motoren i `gradle-constraint-check.yaml`. Løser Gradle-classpath med og uten de sjekkede constraintene. Brukes gjennom workflowen, ikke direkte. |
| `actions/gradle-constraint-check/report` | Oppdaterer issuet fra `gradle-constraint-check.yaml`. Brukes gjennom workflowen, ikke direkte. |
| `actions/playwright-e2e`     | Installerer Playwright-browsere, kjører E2E-tester og laster opp rapport.                                     |
| `actions/next-to-docker`     | **Legacy!** Setter opp `npm`, bygger Next.js-appen, laster opp statiske filer til CDN og bygger Docker-image. |
| `actions/boot-jar-to-docker` | **Legacy!** Bygger `bootJar` og bygger Docker-image.                                                          |
| `actions/npm-cached`         | **Legacy!** Setter opp Node.js og installerer `npm`-avhengigheter med cache.                                  |

## Dependabot

[Dependenator](https://github.com/navikt/dependenator) håndterer vurdering, rettelser, validering og valgfri automatisk fletting av Dependabot-PR-er. Se [hurtigstarten](https://github.com/navikt/dependenator#kom-i-gang) for nye repoer eller [oppgrader en eksisterende installasjon](https://github.com/navikt/dependenator/blob/main/docs/migrering.md#oppgrader-dependenator).

## Delte filer i teamets repoer

[`shared-files-check.yaml`](.github/workflows/shared-files-check.yaml) sjekker at repoene i [`.github/shared-files.yaml`](.github/shared-files.yaml) har en byte-lik `dependency-updates.instructions.md` og følger reglene for `biome.json`, `dependabot.yml` og `applyTo`. [`shared-files-rollout.yaml`](.github/workflows/shared-files-rollout.yaml) startes manuelt. Den viser først bare hva den ville gjort, og åpner nye PR-er med malen når du velger `apply`. Kjør sjekken manuelt under innføring. Sett repovariabelen `SHARED_FILES_CHECK_ENABLED=true` når første utrulling er gjennomgått og sjekken er grønn, for å starte mandagssjekken. Se [docs/shared-files.md](docs/shared-files.md).

## Oppsettguider

- [docs/next-app.md](docs/next-app.md) — oppsett for `next-app-v2.yaml`
- [docs/jvm-app.md](docs/jvm-app.md) — oppsett for `jar-app.yaml`; **Legacy!**: `boot-jar-app.yaml`
- [docs/gradle-dependency-submission.md](docs/gradle-dependency-submission.md) — oppsett for `gradle-dependency-submission.yaml`
- [docs/gradle-constraint-check.md](docs/gradle-constraint-check.md) — oppsett for `gradle-constraint-check.yaml`
- [docs/shared-files.md](docs/shared-files.md) — avvikssjekk og utrulling av delte filer, og oppsett av GitHub-appene

## Versjoner

Lås workflows og actions til full commit-SHA med versjonsnummeret som kommentar (`@<full commit SHA> # vX.Y.Z`). Da kan Dependabot foreslå nye versjoner.

For å publisere en versjon, kjør [Release](.github/workflows/release.yaml) på `main` med et ledig versjonsnummer på formen `vX.Y.Z`. Workflowen oppretter tagg og utgivelse på den valgte commiten og avbryter dersom `main` har flyttet seg.

## Kontakt

Dette prosjektet vedlikeholdes av [navikt/team-esyfo](CODEOWNERS).

Jobber du i [@navikt](https://github.com/navikt), kan du kontakte oss i Slack-kanalen [#esyfo](https://nav-it.slack.com/archives/C012X796B4L).
