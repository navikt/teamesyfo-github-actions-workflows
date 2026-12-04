# Gradle dependency submission

`gradle-dependency-submission.yaml` sender avhengighetsgrafen for `runtimeClasspath` til GitHub, slik at Dependabot varsler om sårbare Maven-biblioteker. Bruk den i repoer som ikke bygger med `jar-app.yaml`. Inputene er beskrevet i workflow-filen.

Jobben som kaller workflowen, må gi `contents: write`. Har repoet flere Gradle-bygg, trenger hvert bygg sin egen caller-workflow med eget navn og egen `build-root-directory`. GitHub har ett snapshot per workflow-navn, så to bygg i samme caller-workflow ville erstattet hverandre.

```yaml
name: Dependency submission

on:
  push:
    branches: [main]
  workflow_dispatch:

permissions:
  contents: read

jobs:
  submit:
    uses: navikt/teamesyfo-github-actions-workflows/.github/workflows/gradle-dependency-submission.yaml@<full commit SHA> # vX.Y.Z
    permissions:
      contents: write
    with:
      java-version: "25"
      exclude-projects: ":build-logic"
```
