# Delte filer i teamets repoer

Noen filer skal være like i alle teamets repoer. Dette repoet eier malen, sjekker at repoene følger den, og åpner PR-er når noen starter utrullingen. Alt annet i repoene er lokalt.

Repoene står i [`.github/shared-files.yaml`](../.github/shared-files.yaml).

## Hva som styres

| Regel | Gjelder | Rettes av |
|---|---|---|
| `.github/instructions/dependency-updates.instructions.md` er byte-lik med [`docs/templates/dependency-updates.instructions.md`](templates/dependency-updates.instructions.md). | Alle repoene. | Utrullingen |
| `biome.json` har `!**/*.md` i `files.includes`, eller `markdown.formatter.enabled: false`. Biome 2.6 formaterer Markdown og gjør `*` i frontmatter-globber om til `_`, slik at `**/*.gradle.kts` blir `**/_.gradle.kts`. | Repoer med `biome.json` eller `biome.jsonc`. | Repoet selv |
| Hver `npm`-oppdatering i `dependabot.yml` ignorerer major-versjoner av `@types/node`, med en liste `update-types: ["version-update:semver-major"]`, eller uten nøklene `update-types` og `versions`. Alle ignore-regler for `@types/node` med `update-types` må ha en liste. | Repoer med npm i Dependabot. | Repoet selv |
| Hver `.github/instructions/**/*.instructions.md` har `applyTo`. Ingen glob, og ingen variant av en glob med `{a,b}`, er tom, har `\` eller har en del som begynner med `_.`. En glob med mer enn 1000 varianter eller klammer som ikke går opp, regnes som ugyldig. | Alle repoene. | Repoet selv |

Denne filen gir Copilot code review stispesifikke instrukser for avhengighetsoppdateringer. Copilot leser filen fra PR-ens head-branch. Organisasjonsinstrukser gjelder på organisasjonsnivå. [Instrukser for Copilot](https://docs.github.com/en/copilot/concepts/prompting-and-context/custom-instructions)

Den agentiske workflowen `dependabot-copilot-fix` har en egen import og en kompilert workflow i konsumentrepoet. Følg [installasjons- og oppgraderingsguiden](dependabot-copilot-fix.md) for å endre hvilken versjon som kjører der.

## Lokale regler

Ikke rediger `dependency-updates.instructions.md` i et repo. Avvikssjekken melder alle endringer, og neste utrulling overskriver dem. Legg repospesifikke regler i en egen fil, for eksempel `.github/instructions/<repo>-dependency-updates.instructions.md`, med `applyTo` for filene de gjelder. Copilot bruker alle instruksjonsfiler med `applyTo` som treffer. `lumi-dependency-updates.instructions.md` i navikt/lumi er et eksempel.

## Avvikssjekken

[`shared-files-check.yaml`](../.github/workflows/shared-files-check.yaml) kan kjøres manuelt på default-branchen fra første dag. Sett repovariabelen `SHARED_FILES_CHECK_ENABLED=true` når oppsettet og første utrulling er ferdige og en manuell sjekk er grønn. Da kjører sjekken også hver mandag. Den leser default-branchen i hvert repo og skriver avvikene i job summary. Jobben feiler når et repo har avvik eller ikke kan leses. Den skriver ingenting i repoene.

Med lese-appen leser jobben med et token som bare har `contents: read`. Uten den bruker jobben `GITHUB_TOKEN`, som bare kan lese offentlige repoer. Interne repoer, for eksempel `esyfo-mcp`, blir da meldt som at de ikke kunne sjekkes. Jobben får aldri nøkkelen til appen som kan skrive.

Loggen og job summary i dette repoet er offentlige, og et repo kan bytte synlighet mens det leses. I GitHub Actions viser sjekken derfor bare navnene på reglene som brytes (`managed-file`, `biome-markdown`, `dependabot-types-node`, `apply-to`), ikke stier eller innhold, for alle repoer. Kjør sjekken lokalt for å se detaljene. Se [Kjøre lokalt](#kjøre-lokalt). Feil fra GitHub-API-et viser bare metode og HTTP-status, ikke stien.

Et arkivert repo som fortsatt står i manifestet, får sjekken til å feile. Fjern det fra manifestet. Det samme gjelder når `dependency-updates.instructions.md` er en mappe, en symlenke eller noe annet enn en vanlig fil.

## Utrullingen

Start **Shared files rollout** manuelt på default-branchen. La `apply` være avslått for å se hva som trengs. `repositories` tar imot reponavn fra manifestet, adskilt med komma. Et tomt felt velger alle. Ukjente navn og et felt med bare skilletegn stopper jobben.

Med `apply` oppretter jobben én ny branch og én PR i hvert repo som trenger malen. Branchen heter `shared-files/dependency-updates-instructions`. Jobben kontrollerer at commiten bare endrer malfilen, og at den har det forventede innholdet. Før hver opprettelse leser den malen og manifestet fra samme, gjeldende commit i kilderepoet. Har en av filene endret seg siden kjøringen startet, stopper utrullingen. Start i så fall en ny workflow fra default-branchen.

| Tilstand i konsumentrepoet | Hva skjer |
|---|---|
| Filen er à jour og det er ingen åpen PR fra branchen | Ferdig. |
| En åpen PR foreslår bare gjeldende mal mot default-branchen | Jobben viser at forslaget allerede er åpent. Gjennomgå PR-en. |
| Det finnes en annen åpen PR fra branchen, eller default-branchen allerede har malen mens en PR er åpen | Jobben ber om manuell gjennomgang. Lukk et foreldet forslag før det merges. |
| Filen avviker og branchen finnes uten åpen PR | Sjekk diff og historikk. Ta vare på arbeid som skal beholdes, slett utrullingsbranchen når det er trygt, og start en ny kjøring for repoet. |

GitHub oppretter branchen bare hvis navnet er ledig. En avbrutt kjøring etter dette punktet kan etterlate en branch. En vanlig oppdatering på default-branchen kan gå gjennom mens PR-en åpnes dersom malstien er uendret og PR-en fortsatt bare foreslår riktig mal. Hvis head byttes, basen spoles tilbake eller en av sjekkene svikter, forsøker jobben å lukke den nyopprettede PR-en. Se gjennom branchen og eventuelle åpne PR-er før du prøver igjen. Mennesker avgjør hvilke PR-er som merges.

### Endre malen og rull den ut

1. Oppdater `docs/templates/dependency-updates.instructions.md` og den identiske kopien i `.github/instructions/` i samme PR. CI sjekker `applyTo` og at de to filene er byte-like.
2. Etter merge, start en tørrkjøring og les summary. Bruk først `repositories` med ett navngitt repo, og kjør deretter med `apply` for samme utvalg.
3. Les diffen mot den gamle filen før merge. Flytt eventuelle regler repoet fortsatt trenger til en separat instruksjonsfil. Når piloten er gjennomgått, velg de øvrige repoene.

En åpen Dependabot-PR får nye reviewinstruksjoner ved neste rebase. Se [veiledningen om Dependabot](dependabot-automerge.md).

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

## Kjøre lokalt

```sh
ruby .github/scripts/shared-files.test.rb
GH_TOKEN=$(gh auth token) ruby .github/scripts/shared-files.rb check
GH_TOKEN=$(gh auth token) ruby .github/scripts/shared-files.rb rollout --repositories bro-frontend
```

`rollout` starter i tørrkjøringsmodus. Workflowen bruker sitt innebygde lesetoken til kilderepoet og et separat token til de valgte konsumentrepoene. For lokal `--apply` må `SOURCE_TOKEN` eller `GH_TOKEN` ha lesetilgang til kilderepoet.
