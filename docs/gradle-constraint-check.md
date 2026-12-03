# Gradle constraint check

`gradle-constraint-check.yaml` finner Gradle-constraints som ikke lenger påvirker hvilken versjon Gradle velger. Typiske eksempler er sikkerhetsgulv for transitive avhengigheter, som LZ4 og Snappy fra Kafka. Når biblioteket som drar inn avhengigheten selv har kommet forbi gulvet, gjør constrainten ingenting. Workflowen sier fra, slik at gulvet ikke blir liggende for alltid.

Workflowen er opt-in og kjører på default-branchen. Den påvirker ikke Dependabot-PR-er, merge queue, automerge eller deploy, og den feiler ikke fordi en constraint kan fjernes.

## Slik virker den

1. Gradle løser de sjekkede configurations, som standard `runtimeClasspath` og `testRuntimeClasspath`, i alle prosjekter i bygget.
2. Gradle løser dem en gang til, etter at constraintene på de sjekkede modulene er fjernet fra alle configurations.
3. Velger Gradle samme versjon av modulen i alle configurations uten constrainten, eller er modulen borte fra grafen, kan constrainten vurderes fjernet.

Kan Gradle ikke løse alle sjekkede configurations uten constraintene, er resultatet ufullstendig. Da anbefales ingen constraint fjernet, og issuet blir stående som det er.

Resultatet står i job summary og som `notice` i kjøringen. På default-branchen holder workflowen ett issue med tittelen **Gradle-constraints som kan fjernes** oppdatert:

- Workflowen oppretter issuet første gang en constraint kan fjernes.
- Den oppdaterer issuet når listen endres.
- Den lukker issuet med en kommentar når ingen constraints kan fjernes lenger.

Workflowen fjerner aldri en constraint selv og åpner ingen PR.

Workflowen har to jobber. `check` kjører Gradle-bygget i repoet og har bare `contents: read` og `packages: read`. `report` oppdaterer issuet med `issues: write`, kjører bare på default-branchen og sjekker ikke ut eller kjører koden i repoet. To kjøringer oppdaterer aldri issuet samtidig.

## Begrensninger

- Workflowen sjekker bare modulene i `modules`. Standard er LZ4 (`at.yawk.lz4:lz4-java` og `org.lz4:lz4-java`) og Snappy (`org.xerial.snappy:snappy-java`).
- Workflowen ser bare på Gradles valg. Noen gulv, for eksempel for Jackson, er lagt inn fordi GitHubs avhengighetsgraf rapporterte en eldre versjon enn Gradle faktisk brukte. Ta ikke med slike moduler i `modules` uten å sjekke avhengighetsgrafen også.
- Workflowen fjerner bare `dependencyConstraints` på de sjekkede modulene. Versjoner fra en platform eller BOM, `resolutionStrategy.force` og direkte avhengigheter blir stående.
- Constraints inne i en vakt som `lockConstraintToVersion` kan også sjekkes. Vakten feiler bygget når Spring Boot-versjonen endres, og fungerer fortsatt som før.

## Inputs

| Input            | Påkrevd | Standard                                                               | Beskrivelse                                                                    |
| ---------------- | ------- | ---------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| `modules`        | Nei     | `at.yawk.lz4:lz4-java org.lz4:lz4-java org.xerial.snappy:snappy-java` | Moduler (`group:name`) som sjekkes. Skilles med mellomrom, komma eller linjeskift. |
| `configurations` | Nei     | `runtimeClasspath testRuntimeClasspath`                                | Configurations som må velge samme versjon uten constrainten.                  |
| `java-version`   | Nei     | `21`                                                                   | Java-versjon for `actions/setup-java`. Bruk samme versjon som bygget.          |

## Krav i consumer-repoet

- Prosjektet bruker Gradle wrapper. `actions/gradle-cached` validerer den.
- Bygget kan kjøres uten configuration cache. Workflowen kjører Gradle med `--no-configuration-cache`.
- Issues er slått på i repoet.
- Private pakker fra GitHub Packages hentes med `ORG_GRADLE_PROJECT_githubUser` og `ORG_GRADLE_PROJECT_githubPassword`, som i `jar-app.yaml`.

## Eksempel

```yaml
name: Gradle constraint check

on:
  schedule:
    - cron: "0 6 * * 1"
      timezone: "Europe/Oslo"
  workflow_dispatch:

permissions: {}

jobs:
  check:
    permissions:
      contents: read
      issues: write
      packages: read
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/gradle-constraint-check.yaml@main
    with:
      java-version: "25"
```

Sjekken kjører én gang i uken, i tillegg til når noen starter den manuelt.

## Kjøre sjekken lokalt

```bash
CONSTRAINT_CHECK_FINDINGS=/tmp/gradle-constraint-check-findings.json \
CONSTRAINT_CHECK_MODULES="at.yawk.lz4:lz4-java org.xerial.snappy:snappy-java" \
CONSTRAINT_CHECK_CONFIGURATIONS="runtimeClasspath testRuntimeClasspath" \
  path/to/teamesyfo-github-actions-workflows/actions/gradle-constraint-check/check.sh
```

Kjør kommandoen fra rotmappen til Gradle-prosjektet. Resultatet skrives til filen i `CONSTRAINT_CHECK_FINDINGS`.
