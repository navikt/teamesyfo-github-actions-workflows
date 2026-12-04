# Delte filer i teamets repoer

Noen filer skal være like i alle teamets repoer. Dette repoet eier malen, sjekker hver uke at repoene følger den, og åpner PR-er når noen starter utrullingen. Alt annet i repoene er lokalt.

Repoene står i [`.github/shared-files.yaml`](../.github/shared-files.yaml).

## Hva som styres

| Regel | Gjelder | Rettes av |
|---|---|---|
| `.github/instructions/dependency-updates.instructions.md` er byte-lik med [`docs/templates/dependency-updates.instructions.md`](templates/dependency-updates.instructions.md). | Alle repoene. | Utrullingen |
| `biome.json` har `!**/*.md` i `files.includes`, eller `markdown.formatter.enabled: false`. Biome 2.6 formaterer Markdown og gjør `*` i frontmatter-globber om til `_`, slik at `**/*.gradle.kts` blir `**/_.gradle.kts`. | Repoer med `biome.json` eller `biome.jsonc`. | Repoet selv |
| Hver `npm`-oppdatering i `dependabot.yml` ignorerer major-versjoner av `@types/node`, med en liste `update-types: ["version-update:semver-major"]`, eller uten nøklene `update-types` og `versions`. Alle ignore-regler for `@types/node` med `update-types` må ha en liste. | Repoer med npm i Dependabot. | Repoet selv |
| Hver `.github/instructions/**/*.instructions.md` har `applyTo`. Ingen glob, og ingen variant av en glob med `{a,b}`, er tom, har `\` eller har en del som begynner med `_.`. En glob med mer enn 1000 varianter eller klammer som ikke går opp, regnes som ugyldig. | Alle repoene. | Repoet selv |

Copilot code review leser bare instruksjonene i repoet til PR-en, fra head-branchen. Derfor må filen ligge i hvert repo, og den kan ikke arves fra et annet repo eller fra organisasjonen.

## Lokale regler

Ikke rediger `dependency-updates.instructions.md` i et repo. Avvikssjekken melder alle endringer, og neste utrulling overskriver dem. Legg repospesifikke regler i en egen fil, for eksempel `.github/instructions/<repo>-dependency-updates.instructions.md`, med `applyTo` for filene de gjelder. Copilot bruker alle instruksjonsfiler med `applyTo` som treffer. `lumi-dependency-updates.instructions.md` i navikt/lumi er et eksempel.

## Avvikssjekken

[`shared-files-check.yaml`](../.github/workflows/shared-files-check.yaml) kjører hver mandag, og når noen starter den manuelt på default-branchen. Den leser default-branchen i hvert repo og skriver avvikene i job summary. Jobben feiler når et repo har avvik eller ikke kan leses. Den skriver ingenting i repoene.

Med lese-appen leser jobben med et token som bare har `contents: read`. Uten den bruker jobben `GITHUB_TOKEN`, som bare kan lese offentlige repoer. Interne repoer, for eksempel `esyfo-mcp`, blir da meldt som at de ikke kunne sjekkes. Jobben får aldri nøkkelen til appen som kan skrive.

Loggen og job summary i dette repoet er offentlige, og et repo kan bytte synlighet mens det leses. I GitHub Actions viser sjekken derfor bare navnene på reglene som brytes (`managed-file`, `biome-markdown`, `dependabot-types-node`, `apply-to`), ikke stier eller innhold, for alle repoer. Kjør sjekken lokalt for å se detaljene. Se [Kjøre lokalt](#kjøre-lokalt). Feil fra GitHub-API-et viser bare metode og HTTP-status, ikke stien.

Et arkivert repo som fortsatt står i manifestet, får sjekken til å feile. Fjern det fra manifestet. Det samme gjelder når `dependency-updates.instructions.md` er en mappe, en symlenke eller noe annet enn en vanlig fil.

## Utrullingen

[`shared-files-rollout.yaml`](../.github/workflows/shared-files-rollout.yaml) kjører bare når noen starter den manuelt på default-branchen.

- Uten `apply` viser den bare hva den ville gjort. Da bruker den lese-appen, eller `GITHUB_TOKEN` når lese-appen ikke er satt opp. Repovariabelen `SHARED_FILES_ROLLOUT_APP_SLUG` må være satt også da, fordi den sier hvilke PR-er som er utrullingens.
- Med `apply` åpner eller oppdaterer den PR-er med skrive-appen. Bare en kjøring med `apply` får miljøet med nøkkelen til den.
- `repositories` begrenser kjøringen til noen av repoene i manifestet, adskilt med komma. Tom betyr alle. Et navn som ikke står i manifestet, eller en verdi med bare skilletegn, stopper jobben før den lager et token.
- For hvert repo der filen avviker eller mangler, åpner den én PR fra branchen `shared-files/dependency-updates-instructions` mot default-branchen. PR-en endrer bare `dependency-updates.instructions.md`.
- Finnes det en åpen PR fra branchen, legger den en ny commit på den, eller lar den være når den allerede har malen. Den gjenbruker bare en PR som appen har åpnet mot default-branchen, og som totalt bare endrer `dependency-updates.instructions.md`. En PR som døper om en annen fil til denne, godtas ikke. Det gjør heller ikke flere åpne PR-er fra branchen, eller en PR der malstien er en symlenke eller mappe.
- Finnes branchen uten åpen PR, flytter den branchen fram bare når default-branchen allerede inneholder alle commitene på den, for eksempel etter en merge.
- I alle andre tilfeller melder den repoet som feilet og rører ingenting. Da må noen rydde opp i branchen manuelt.
- Den force-pusher aldri. Hver commit lages på den tippen den har sjekket. Før branchen flyttes, sjekker den at commiten bare endrer `dependency-updates.instructions.md`. GitHub avviser oppdateringen hvis noen har pushet i mellomtiden. PR-ene fra branchen sjekkes på nytt rett før og rett etter at branchen flyttes: at det er én åpen PR, at den er utrullingens mot default-branchen, og at head-commiten er den forventede. Endrer de seg før, flyttes ikke branchen. En ny PR åpnes bare når branchen fortsatt peker på utrullingens commit og ingen PR er åpen fra den. Endrer noe seg etter at branchen er flyttet, melder utrullingen repoet som feilet, slik at noen kan sjekke det. Byttes default-branchen under kjøringen, eller endres den slik at PR-en ville fått andre endringer enn malfilen, stopper den. Den stopper også for et repo der default-branchen heter `shared-files/dependency-updates-instructions`. GitHub åpner en PR fra branchen, ikke fra en commit. Peker ikke den nye PR-en på commiten som utrullingen laget, lukker utrullingen den igjen og melder repoet som feilet.
- Den viser ikke PR-numre eller andre detaljer fra repoene, bare en fast status per repo.
- Den merger aldri, og den retter ikke de andre reglene.

### Når utrullingen feiler for et repo

En feil etter at branchen er skrevet kan etterlate branchen `shared-files/dependency-updates-instructions` med en ny commit, og kanskje en åpen eller lukket PR. Det kan for eksempel skje når PR-en ikke kan åpnes eller lukkes. Neste kjøring melder repoet som feilet igjen til dette er ryddet:

1. Lukk åpne PR-er fra branchen som utrullingen ikke kan bruke: PR-er som en annen enn skrive-appen har åpnet, PR-er mot en annen base enn default-branchen, og PR-er som endrer mer enn `dependency-updates.instructions.md`. Er det flere åpne PR-er fra branchen, beholder du høyst én av dem. Ta vare på arbeidet i en PR du lukker, slik steg 2 beskriver.
2. Sammenlign branchen med default-branchen.
   - Endrer den bare `dependency-updates.instructions.md`, kan du slette branchen. Neste kjøring lager den på nytt.
   - Har den andre endringer, kan de være noen andres arbeid. Lag en ny branch fra den med et annet navn, slik at arbeidet blir tatt vare på, og slett deretter `shared-files/dependency-updates-instructions`.
3. Start utrullingen på nytt for repoet.
Slik endrer du malen:

1. Endre `docs/templates/dependency-updates.instructions.md` i en PR, og merge den.
2. Start **Shared files rollout** uten `apply`, og les summary.
3. Start den igjen med `apply`.
4. Review og merge PR-ene i repoene.

En åpen Dependabot-PR får de nye instruksjonene først når Dependabot rebaser den. Se [docs/dependabot-automerge.md](dependabot-automerge.md).

## Oppsett av GitHub-appene

Lesing og skriving bruker hver sin app i hvert sitt miljø. Den som har en apps private nøkkel, kan lage token for alle repoer og tilganger appen har, uansett hva workflowen ber om. Derfor får avvikssjekken og tørrkjøringen bare nøkkelen til lese-appen. Bare en utrulling med `apply` får nøkkelen til skrive-appen.

| | Lese-appen | Skrive-appen |
|---|---|---|
| Brukes av | avvikssjekken og tørrkjøringer | utrullinger med `apply` |
| Miljø | `shared-files-read` | `shared-files-rollout` |
| `Contents` | Read-only | Read and write: blob, tree, commit og branch |
| `Pull requests` | Read-only | Read and write: åpne og lukke PR-er |
| `Metadata` | Read-only (obligatorisk) | Read-only (obligatorisk) |
| Organization permissions | ingen | ingen |
| `Workflows` | ingen | ingen, fordi utrullingen aldri skriver i `.github/workflows/` |
| Påkrevd | nei, men uten den sjekkes bare offentlige repoer | ja, for `apply` |

Begge appene installeres på `navikt` med **Only select repositories** og nøyaktig repoene i `.github/shared-files.yaml`, også dette repoet. Legg et nytt repo til i installasjonene før du legger det i manifestet, og fjern det fra installasjonene når det fjernes fra manifestet. Bruk egne apper, for eksempel `teamesyfo-shared-files-read` og `teamesyfo-shared-files`. Gjenbruk en eksisterende app bare hvis den har nøyaktig denne installasjonen og disse tilgangene. Appeieren bekrefter installasjon og tilganger før nøkkelen legges inn.

Tokenene som jobbene lager, gjelder bare repoene i manifestet, eller repoene utrullingen kjører for. Mangler appen tilgang til ett av dem, feiler jobben når den lager tokenet, før den leser eller skriver noe.

I dette repoet:

1. Opprett miljøene `shared-files-read` og `shared-files-rollout` i Settings -> Environments. Begrens begge til default-branchen under **Deployment branches and tags** ved å velge **Selected branches and tags** og legge bare til default-branchen. Ikke legg required reviewers på `shared-files-read`, fordi avvikssjekken kjører etter tidsplan. `shared-files-rollout` kan ha required reviewers. Test miljøene slik [docs/dependabot-automerge.md](dependabot-automerge.md#quick-start) beskriver, før du legger inn nøklene. Kjører en jobb før miljøet finnes, oppretter GitHub miljøet uten branchregler.
2. Legg inn **miljøvariabelen** `SHARED_FILES_APP_CLIENT_ID` og **miljøhemmeligheten** `SHARED_FILES_APP_PRIVATE_KEY` i hvert miljø. I hvert miljø skal de høre til appen for det miljøet. Legg aldri nøkkelen til skrive-appen i `shared-files-read`.
3. Legg inn **repovariabelen** `SHARED_FILES_ROLLOUT_APP_SLUG` med slugen til skrive-appen. Utrullingen bruker den til å kjenne igjen sine egne PR-er, også i en tørrkjøring. Med `apply` stopper den hvis appen i `shared-files-rollout` har en annen slug.

## Kjøre lokalt

```sh
ruby .github/scripts/shared-files.test.rb
GH_TOKEN=$(gh auth token) ruby .github/scripts/shared-files.rb check
GH_TOKEN=$(gh auth token) APP_SLUG="appens-slug" ruby .github/scripts/shared-files.rb rollout --repositories bro-frontend
```

`rollout` skriver bare med `--apply`. `APP_SLUG` er slugen til skrive-appen, som eier utrullingens PR-er.
