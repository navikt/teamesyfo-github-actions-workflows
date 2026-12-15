# Team eSyfo reusable GitHub Actions workflows

Dette repoet samler reusable workflows og composite actions for Team eSyfo sine GitHub-repoer. README-en er en kort inngangsside. Detaljerte oppsettguider ligger i [docs/](docs/).

## Reusable workflows for consumer-repoer

| Workflow-fil                                  | Kort beskrivelse                                                                                                              | Mer dokumentasjon                                            |
| --------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------ |
| `.github/workflows/next-app-v2.yaml`          | Next.js-workflow med `pnpm`, `actions/setup-pnpm`, `actions/build-next-app`, merge-gate og sperrer mot publisering og deploy fra merge queue. | [docs/next-app.md](docs/next-app.md)                         |
| `.github/workflows/jar-app.yaml`              | JVM-workflow for `shadowJar`-baserte apper i GCP.                                                                             | [docs/jvm-app.md](docs/jvm-app.md)                           |
| `.github/workflows/gradle-dependency-submission.yaml` | Sender Gradle-avhengighetsgrafen for `runtimeClasspath` til GitHub, slik at Dependabot varsler om sårbare Maven-biblioteker. For repoer som ikke bruker `jar-app.yaml`. | [docs/gradle-dependency-submission.md](docs/gradle-dependency-submission.md) |
| `.github/workflows/dependabot-automerge-v2.yaml` | Godkjenner patch- og minor-oppdateringer fra Dependabot og actions som flyttes til en ny commit, etter tidsplan, og legger dem i merge queue. Ber Copilot om review av resten, for eksempel major-oppdateringer. Reviewen kan slås av med `copilot-review: false` i repoer som bruker `dependabot-copilot-fix`. Nøkkelen til GitHub-appen ligger i et miljø som bare default-branchen får bruke. | [docs/dependabot-automerge.md](docs/dependabot-automerge.md) |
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
| `actions/dependabot-automerge` | Motoren i `dependabot-automerge-v2.yaml`. Brukes gjennom workflowen, ikke direkte.                          |
| `actions/dependabot-automerge/review` | Ber Copilot om review av Dependabot-PR-er som v2 ikke merger selv. Brukes gjennom workflowen, ikke direkte. |
| `actions/dependabot-automerge/copilot-fix` | Velger Dependabot-PR-en som Copilot skal analysere og rette i den agentiske workflowen `dependabot-copilot-fix` (pilot), og tar imot `/copilot-fix <instruks>` i PR-kommentarer. Den delte delen ligger i `.github/workflows/shared/dependabot-copilot-fix.md`. |
| `actions/next-to-docker`     | **Legacy!** Setter opp `npm`, bygger Next.js-appen, laster opp statiske filer til CDN og bygger Docker-image. |
| `actions/boot-jar-to-docker` | **Legacy!** Bygger `bootJar` og bygger Docker-image.                                                          |
| `actions/npm-cached`         | **Legacy!** Setter opp Node.js og installerer `npm`-avhengigheter med cache.                                  |

## Delte filer i teamets repoer

[`shared-files-check.yaml`](.github/workflows/shared-files-check.yaml) sjekker at repoene i [`.github/shared-files.yaml`](.github/shared-files.yaml) har en byte-lik `dependency-updates.instructions.md` og følger reglene for `biome.json`, `dependabot.yml` og `applyTo`. [`shared-files-rollout.yaml`](.github/workflows/shared-files-rollout.yaml) startes manuelt. Den viser først bare hva den ville gjort, og åpner nye PR-er med malen når du velger `apply`. Kjør sjekken manuelt under innføring. Sett repovariabelen `SHARED_FILES_CHECK_ENABLED=true` når første utrulling er gjennomgått og sjekken er grønn, for å starte mandagssjekken. Se [docs/shared-files.md](docs/shared-files.md).

## Oppsettguider

- [docs/next-app.md](docs/next-app.md) — oppsett for `next-app-v2.yaml`
- [docs/jvm-app.md](docs/jvm-app.md) — oppsett for `jar-app.yaml`; **Legacy!**: `boot-jar-app.yaml`
- [docs/gradle-dependency-submission.md](docs/gradle-dependency-submission.md) — oppsett for `gradle-dependency-submission.yaml`
- [docs/dependabot-automerge.md](docs/dependabot-automerge.md) — oppsett for `dependabot-automerge-v2.yaml` og migrering fra v1
- [docs/dependabot-copilot-fix.md](docs/dependabot-copilot-fix.md) — workflow der Copilot retter Dependabot-PR-er som v2 overlater til et menneske
- [docs/gradle-constraint-check.md](docs/gradle-constraint-check.md) — oppsett for `gradle-constraint-check.yaml`
- [docs/shared-files.md](docs/shared-files.md) — avvikssjekk og utrulling av delte filer, og oppsett av GitHub-appene

## Versjoner

Repoet har semver-tags fra `v1.0.0`. Pin workflows og actions til full commit-SHA med versjonen som kommentar: `@<full commit SHA> # vX.Y.Z`. Da foreslår Dependabot nye versjoner. En ny versjon lages med workflowen [Release](.github/workflows/release.yaml); se [docs/dependabot-automerge.md#releases](docs/dependabot-automerge.md#releases).

## Kontakt

Dette prosjektet vedlikeholdes av [navikt/team-esyfo](CODEOWNERS).

Jobber du i [@navikt](https://github.com/navikt), kan du kontakte oss i Slack-kanalen [#esyfo](https://nav-it.slack.com/archives/C012X796B4L).
