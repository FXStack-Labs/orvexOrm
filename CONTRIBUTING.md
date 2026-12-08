# Contribuer à OrvexORM

Merci de vouloir améliorer OrvexORM. Ce guide réunit ce qu'il faut savoir pour lancer les tests,
respecter les conventions du code et publier une version.

## Prérequis

- **Lua 5.4** (l'interpréteur `lua` dans le `PATH`) et **luacheck 1.2.0**, la version de la CI
  (installée comme en CI : les trois rocks vérifiés par `scripts/luacheck/rocks.sha256`, puis
  `luarocks install --deps-mode=none`). Le code tourne sous FiveM, mais les tests se lancent hors du
  jeu, avec un Lua standard. **Sans Lua local**, Docker suffit : voir plus bas
  `scripts/lua-tests.sh` et `scripts/luacheck.sh`.

- **Bun** pour le pilote (`driver/`) et la documentation (`docs/`). N'utilise ni npm, ni npx, ni
  pnpm, ni yarn. Node 22 ne sert que de runtime aux tests du bundle.
- **Docker**, pour les bases de test du pilote (MySQL, MariaDB, PostgreSQL) et pour les images
  d'outillage (Lua, luacheck, Node 22).

## Lancer les tests et le lint

Toutes les commandes se lancent **depuis la racine du dépôt** : les `require` des suites partent
de là.

```bash
# Toutes les suites, comme la CI
for f in tests/test_*.lua; do lua "$f" || echo "FAIL $f"; done
# La CI lance aussi la spec de la sonde FXServer, hors de tests/test_*.lua
lua tests/fivem/spec/report_spec.lua

# Une seule suite
lua tests/test_core_builder.lua

# Lint
luacheck .
```

Sans Lua ni luacheck installés, les mêmes contrôles passent par Docker :

```bash
sh scripts/lua-tests.sh                          # toutes les suites tests/test_*.lua, image Lua épinglée par digest
sh scripts/lua-tests.sh tests/test_release.lua   # une suite, sortie complète
sh scripts/lua-tests.sh tests/fivem/spec/report_spec.lua   # la spec de la sonde, lancée aussi par la CI
sh scripts/luacheck.sh                           # luacheck 1.2.0 (image construite depuis scripts/luacheck/Dockerfile)
```

`scripts/lua-tests.sh` lit l'image dans `driver/tests/docker/compose.yml` (profil `tools`) et monte
le dépôt en lecture seule. `scripts/luacheck.sh` construit l'image `orvex-luacheck:1.2.0-<empreinte>` au premier
appel (accès réseau nécessaire une fois). L'empreinte vient du `Dockerfile` et de `rocks.sha256` :
modifier l'un d'eux reconstruit l'image. Elle installe les mêmes rocks que la CI, vérifiés par la
même liste d'empreintes.

Une suite qui échoue se termine avec un code de sortie non nul. `tests/benchmark.lua` n'est pas
lancé par la CI.

### Écrire une suite

- Une suite est un fichier autonome `tests/test_<zone>.lua`, sans framework.
- Les nouvelles suites utilisent `local T = require("tests.support.harness")` et se terminent
  par `T.finish()`.
- Les tests de modèle utilisent `require("tests.support.fivem_mock")` : le SQL envoyé est dans
  `Mock.log` (`Mock.log[1].sql`, `Mock.log[1].params`) et on file les résultats de la base avec
  `Mock.results[n]`.
- Pour une correction de bug, écris d'abord le test qui échoue, puis la correction.

## Conventions du code

- **En-tête** : chaque fichier commence par `-- chemin/fichier.lua`. Les sections sont séparées
  par `-- ─── Titre ───` et documentées avec les annotations LuaLS (`---@class`, `---@param`...).
- **Modules** : chaque module se termine par `OrvexX = X; return X`, et importe ses dépendances
  avec `OrvexX or require("chemin.module")`, ce qui le rend chargeable par FiveM comme par les
  tests.
- **Nouveau fichier** : ajoute-le à `server_scripts` dans `fxmanifest.lua`, au bon endroit de
  l'ordre de chargement (utils, database, core, core/model, lib), et déclare sa globale dans
  `orvexGlobals` de `.luacheckrc`. Une nouvelle native FiveM se déclare dans `fivemGlobals` de
  `.luacheckrc` et dans `diagnostics.globals` de `.luarc.json`.
- **Nommage** : camelCase pour les fonctions et les variables locales, PascalCase pour les tables
  de module, UPPER_SNAKE pour les constantes, `_prive` pour les champs privés. Les méthodes
  s'écrivent `function X:m()`, les helpers internes sont des `local function`.
- **Erreurs** : `Helpers.ensure(cond, msg)` avec `string.format`. Toute erreur de la librairie
  commence par `[OrvexORM]`. `utils/errors.lua` sert aux erreurs d'API (Studio).
- **SQL** :
  - toute requête passe par `Logger.query` ;
  - toute écriture invalide le cache de sa table ;
  - les valeurs passent **toujours** en paramètres liés (`?`), jamais interpolées dans le SQL ;
  - une condition avec opérateur dans un `where` exige `ORM.op(...)`.
- **Types publics** : une nouvelle API publique se déclare aussi dans `lib/types/orvexorm.d.lua`.

## Le pilote (`driver/`)

Le pilote est écrit en TypeScript et construit en `dist/orvex-driver.js`, qui est commité : c'est
ce fichier que FXServer charge. Après toute modification de `driver/src`, reconstruis-le et commite
le résultat avec le code.

```bash
cd driver
bun ci
bun run typecheck && bun run lint
bun run test                  # unitaires
bun run test:coverage         # unitaires avec le seuil de bunfig.toml (rapport lcov dans coverage/)
bun run build                 # deux builds successifs donnent le même sha256 de dist/orvex-driver.js
bun run test:smoke            # le bundle construit, chargé comme dans FXServer
bun run test:node22           # code de connexion bundlé sous Node 22 (image node22 de compose.yml)

# Tests contre de vraies bases
sh tests/docker/up.sh         # démarre les sept serveurs (et génère les certificats de test)
bun run test:integration
bun run test:conformance
bun run test:recovery         # redémarrage d'une base sous charge
bun run test:hostname         # TLS par nom DNS, pilote lancé dans un conteneur sur le réseau Docker
sh tests/docker/down.sh       # arrête les serveurs et supprime leurs données
```

Les serveurs de `driver/tests/docker/compose.yml` (projet `orvex-driver-it`) n'écoutent que sur
`127.0.0.1`. Si un port est déjà pris, `up.sh` échoue : libère-le avant de relancer.

| Service | Base | Port local |
|---|---|---|
| `mysql80` | MySQL 8.0 | 33080 |
| `mysql84` | MySQL 8.4 (et socket Unix dans `tests/docker/run/mysql84`) | 33084 |
| `mariadb104` | MariaDB 10.4 | 33104 |
| `mariadb114` | MariaDB 11.4, TLS | 33114 |
| `mariadb114-notls` | MariaDB 11.4 sans TLS (cas `TLS_UNAVAILABLE`) | 33115 |
| `postgres14` | PostgreSQL 14 | 35414 |
| `postgres17` | PostgreSQL 17 | 35417 |

Les utilisateurs de test sont créés par `driver/tests/docker/init/*.sql`. Le fuzz nocturne affiche sa graine :
`ORVEX_FUZZ_SEED=<graine> ORVEX_FUZZ_RUNS=1000000 bun test tests/unit/fuzz` rejoue un échec.

Aucune dépendance d'exécution n'entre dans le bundle (`mysql2` et `pg` ne servent que d'oracles de
test), et la cryptographie passe uniquement par `node:crypto`.

## Documentation

Le site de documentation (Docusaurus) est dans `docs/`. L'anglais est la langue par défaut du
site (servi à la racine) : sa source est `docs/docs/`. La version française
(`docs/i18n/fr/docusaurus-plugin-content-docs/current/`, servie sous `/fr/`) reprend exactement la
même structure de titres `##` / `###`.

```bash
cd docs
bun ci
bun run check:i18n   # même structure de titres en EN et en FR, libellé de version, doc 1.3.0 gardée
bun run check:legacy # pas d'oxmysql ni de mysql-async hors du guide de migration et de la doc 1.3.0
bun run test         # scripts de la doc (libellé de version, contrôle ci-dessus)
bun run typecheck
bun run build
bun run start        # serveur local
```

Versions de la doc ([ADR 0012](docs/adr/0012-versions-de-la-doc.md)) : `docs/docs/` décrit la
version en cours (« 2.0 (préversion) » tant que `fxmanifest.lua` porte un suffixe, « 2.0.1
(préversion) » pour une préversion corrective), et `docs/versioned_docs/version-1.3.0/` garde la
doc figée de la 1.3.0 (copie française dans `docs/i18n/fr/docusaurus-plugin-content-docs/version-1.3.0/`),
avec le bandeau « non maintenue » et `noindex`. On ne modifie pas une version figée, sauf pour
corriger un lien.

Tout changement visible pour un utilisateur s'accompagne d'une entrée dans la section
`## [Non publié]` de `CHANGELOG.md`, en français, sous **Ajouts**, **Corrections** ou
**Changements cassants**.

## Commits

- [Conventional Commits](https://www.conventionalcommits.org/fr/) avec un scope :
  `fix(builder): ...`, `feat(schema): ...`, `docs: ...`, `ci: ...`, `chore(release): X.Y.Z`.
- Les GitHub Actions sont épinglées par SHA complet, avec la version en commentaire
  (`uses: actions/checkout@<sha> # v7.0.1`).

## Publier une version

Le numéro de version a une seule source : `version` dans `fxmanifest.lua`.

1. **Choisir le numéro** selon le [versionnage sémantique](https://semver.org/lang/fr/) :
   - **version majeure** (`2.0.0`) **dès que la section `[Non publié]` contient des
     « Changements cassants »**, même un seul ;
   - version mineure (`1.4.0`) pour des ajouts sans changement cassant ;
   - version corrective (`1.3.1`) pour des corrections seules.
2. Mettre à jour `version` dans `fxmanifest.lua`.
3. Renommer `## [Non publié]` en `## [X.Y.Z] - AAAA-MM-JJ` dans `CHANGELOG.md` et rouvrir une
   section `## [Non publié]` vide au-dessus. Pour une version stable qui suit des préversions
   (`2.0.0` après `2.0.0-rc.N`), la section `## [X.Y.Z]` reprend tout le contenu des sections
   `-rc.N` et de `[Non publié]`, fusionné sous les mêmes titres, et les sections `-rc.N` sont
   retirées : la section stable doit se lire seule.
4. Faire le commit sur `main` : `chore(release): X.Y.Z`.
5. Sur ce commit, vérifier avant de taguer :
   - `ORVEX_RELEASE_TAG=vX.Y.Z lua tests/test_release.lua` (ou, sans Lua local,
     `ORVEX_RELEASE_TAG=vX.Y.Z sh scripts/lua-tests.sh tests/test_release.lua`, qui utilise l'image Lua épinglée) ;
   - `sh scripts/release-notes.sh X.Y.Z` : les notes que publiera la release ;
   - pour une préversion, la recette FXServer de `tests/fivem/CHECKLIST.md` (section 13) ;
   - `git status --short` vide.
6. Poser le tag `vX.Y.Z` sur ce commit et le pousser.
7. Doc : l'étiquette « préversion » et le bandeau suivent `fxmanifest.lua` et disparaissent seuls
   avec une version stable. Avant de passer `main` à la préversion d'une version majeure suivante,
   fige la doc de la version stable en cours (`cd docs && bun run docusaurus docs:version X.Y.Z`,
   qui crée aussi la copie française dans `docs/i18n/fr/docusaurus-plugin-content-docs/version-X.Y.Z` :
   vérifier sa présence), comme la 1.3.0 : `bun run check:i18n` l'exige. Une préversion de la
   même version majeure (`2.0.1-rc.1`, `2.1.0-rc.1`) ne demande pas de copie figée (ADR 0012).

Le workflow `release.yml` refuse un tag qui ne pointe pas sur un commit de `main`, une version
de `fxmanifest.lua` différente du tag, un `CHANGELOG.md` sans section `## [X.Y.Z]` datée, ou une
section `## [Non publié]` qui n'est pas vide sur le commit tagué (`tests/test_release.lua`, lancé
avec le nom du tag). Les notes de la release GitHub sont la section `## [X.Y.Z]` du CHANGELOG,
précédée des étapes d'installation (`scripts/release-notes.sh`). Entre deux versions, y compris pendant une bêta, les nouvelles entrées vont
dans `[Non publié]` sans toucher à la version du manifeste.
