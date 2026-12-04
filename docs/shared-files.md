# Delte filer i teamets repoer

Noen filer skal være like i alle teamets repoer. Dette repoet eier malen, sjekker hver uke at repoene følger den, og åpner PR-er når noen starter utrullingen. Alt annet i repoene er lokalt.

Repoene står i [`.github/shared-files.yaml`](../.github/shared-files.yaml).

## Hva som styres

| Regel | Gjelder | Rettes av |
|---|---|---|
| `.github/instructions/dependency-updates.instructions.md` er byte-lik med [`docs/templates/dependency-updates.instructions.md`](templates/dependency-updates.instructions.md). | Alle repoene. | Utrullingen |
| `biome.json` har `!**/*.md` i `files.includes`, eller `markdown.formatter.enabled: false`. Biome 2.6 formaterer Markdown og gjør `*` i frontmatter-globber om til `_`, slik at `**/*.gradle.kts` blir `**/_.gradle.kts`. | Repoer med `biome.json` eller `biome.jsonc`. | Repoet selv |
| Hver `npm`-oppdatering i `dependabot.yml` ignorerer major-versjoner av `@types/node`, med `update-types: ["version-update:semver-major"]` eller uten `update-types` og `versions`. | Repoer med npm i Dependabot. | Repoet selv |
| Hver `.github/instructions/**/*.instructions.md` har `applyTo`, og ingen glob har en del som begynner med `_.`, en tom glob eller `\`. | Alle repoene. | Repoet selv |

Copilot code review leser bare instruksjonene i repoet til PR-en, fra head-branchen. Derfor må filen ligge i hvert repo, og den kan ikke arves fra et annet repo eller fra organisasjonen.

## Lokale regler

Ikke rediger `dependency-updates.instructions.md` i et repo. Avvikssjekken melder alle endringer, og neste utrulling overskriver dem. Legg repospesifikke regler i en egen fil, for eksempel `.github/instructions/<repo>-dependency-updates.instructions.md`, med `applyTo` for filene de gjelder. Copilot bruker alle instruksjonsfiler med `applyTo` som treffer. `lumi-dependency-updates.instructions.md` i navikt/lumi er et eksempel.

## Avvikssjekken

[`shared-files-check.yaml`](../.github/workflows/shared-files-check.yaml) kjører hver mandag, og når noen starter den manuelt på default-branchen. Den leser default-branchen i hvert repo og skriver avvikene i job summary. Jobben feiler når et repo har avvik eller ikke kan leses. Den skriver ingenting i repoene.

Med GitHub-appen leser jobben med et token som bare har `contents: read`. Uten appen bruker den `GITHUB_TOKEN`, som bare kan lese offentlige repoer. Interne repoer, for eksempel `esyfo-mcp`, blir da meldt som at de ikke kunne sjekkes.

Loggen og job summary i dette repoet er offentlige. For et repo som ikke er offentlig, viser sjekken derfor bare navnene på reglene som brytes (`managed-file`, `biome-markdown`, `dependabot-types-node`, `apply-to`), ikke stier eller innhold. Også lokalt vises bare regelnavnene. Se filene i repoet for detaljer. Feil fra GitHub-API-et viser bare metode og HTTP-status, ikke stien.

Et arkivert repo som fortsatt står i manifestet, får sjekken til å feile. Fjern det fra manifestet.

## Utrullingen

[`shared-files-rollout.yaml`](../.github/workflows/shared-files-rollout.yaml) kjører bare når noen starter den manuelt på default-branchen, og den trenger GitHub-appen.

- Uten `apply` viser den bare hva den ville gjort, med et token som bare kan lese.
- `repositories` begrenser kjøringen til noen av repoene i manifestet, adskilt med komma. Tom betyr alle. Et navn som ikke står i manifestet, eller en verdi med bare skilletegn, stopper jobben før den lager et token.
- For hvert repo der filen avviker eller mangler, åpner den én PR fra branchen `shared-files/dependency-updates-instructions` mot default-branchen. PR-en endrer bare `dependency-updates.instructions.md`.
- Finnes det en åpen PR fra branchen, legger den en ny commit på den, eller lar den være når den allerede har malen. Den gjenbruker bare en PR som appen har åpnet mot default-branchen, og som totalt bare endrer `dependency-updates.instructions.md`. En PR som døper om en annen fil til denne, godtas ikke.
- Finnes branchen uten åpen PR, flytter den branchen fram bare når default-branchen allerede inneholder alle commitene på den, for eksempel etter en merge.
- I alle andre tilfeller melder den repoet som feilet og rører ingenting. Da må noen rydde opp i branchen manuelt.
- Den force-pusher aldri. Hver commit lages på den tippen den har sjekket, og GitHub avviser oppdateringen hvis noen har pushet i mellomtiden. GitHub åpner en PR fra branchen, ikke fra en commit. Peker ikke den nye PR-en på commiten som utrullingen laget, lukker utrullingen den igjen og melder repoet som feilet.
- Den viser ikke PR-numre eller andre detaljer fra repoene, bare en fast status per repo.
- Feiler den etter at branchen er skrevet, for eksempel når PR-en ikke kan åpnes eller lukkes, kan branchen `shared-files/dependency-updates-instructions` ha en ny commit eller ha fått en PR. Før neste kjøring må noen sjekke branchen og åpne PR-er fra den i repoet: lukk en PR som ikke bare endrer `dependency-updates.instructions.md`, og slett branchen hvis den har commits som ikke er utrullingens. Ellers melder neste kjøring repoet som feilet igjen.
- Den merger aldri, og den retter ikke de andre reglene.

Slik endrer du malen:

1. Endre `docs/templates/dependency-updates.instructions.md` i en PR, og merge den.
2. Start **Shared files rollout** uten `apply`, og les summary.
3. Start den igjen med `apply`.
4. Review og merge PR-ene i repoene.

En åpen Dependabot-PR får de nye instruksjonene først når Dependabot rebaser den. Se [docs/dependabot-automerge.md](dependabot-automerge.md).

## Oppsett av GitHub-appen

Avvikssjekken og utrullingen får appens private nøkkel. Med nøkkelen kan man lage token for alle repoer og tilganger som appen har, uansett hva workflowene ber om. Derfor er dette et krav: appen skal være installert bare på repoene i manifestet, og ha bare tilgangene under. Bruk en egen app, for eksempel `teamesyfo-shared-files`. Gjenbruk en eksisterende app bare hvis installasjonen og tilgangene er nøyaktig disse. Appeieren bekrefter installasjon og tilganger før nøkkelen legges inn.

Appen trenger:

- **Repository permissions:**
  - `Contents`: Read and write. Utrullingen lager branchen og committen.
  - `Pull requests`: Read and write. Utrullingen åpner PR-en.
  - `Metadata`: Read-only. Den er obligatorisk.
- **Organization permissions:** ingen.
- **Workflows:** ingen. Utrullingen skriver aldri i `.github/workflows/`.
- **Installasjon:** på `navikt`, med **Only select repositories** og nøyaktig repoene i `.github/shared-files.yaml`, også dette repoet. Legg et nytt repo til i installasjonen før du legger det i manifestet, og fjern repoer fra installasjonen når de fjernes fra manifestet.

Tokenene som jobbene lager, har bare de tilgangene jobben trenger, og bare for repoene i manifestet. Avvikssjekken har `contents: read`. Utrullingen har `contents: read` og `pull-requests: read` i en tørrkjøring og `contents: write` og `pull-requests: write` med `apply`, og bare for repoene den kjører for. Mangler appen tilgang til ett av repoene, feiler jobben når den lager tokenet, før den leser eller skriver noe.

I dette repoet:

1. Opprett miljøet `shared-files` i Settings -> Environments. Under **Deployment branches and tags** velger du **Selected branches and tags** og legger bare til default-branchen. Ikke legg til required reviewers, fordi avvikssjekken kjører etter tidsplan. Test miljøet slik [docs/dependabot-automerge.md](dependabot-automerge.md#quick-start) beskriver, før du legger inn nøkkelen. Kjører avvikssjekken før miljøet finnes, oppretter GitHub miljøet uten branchregler.
2. Legg inn **miljøvariabelen** `SHARED_FILES_APP_CLIENT_ID` med appens client ID.
3. Legg inn **miljøhemmeligheten** `SHARED_FILES_APP_PRIVATE_KEY` med en privat nøkkel for appen.

## Kjøre lokalt

```sh
ruby .github/scripts/shared-files.test.rb
GH_TOKEN=$(gh auth token) ruby .github/scripts/shared-files.rb check
GH_TOKEN=$(gh auth token) APP_SLUG="appens-slug" ruby .github/scripts/shared-files.rb rollout --repositories bro-frontend
```

`rollout` skriver bare med `--apply`. `APP_SLUG` sier hvilken app som eier utrullingens PR-er.
