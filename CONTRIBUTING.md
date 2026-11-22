# Contribuer à OrvexORM

Merci de vouloir améliorer OrvexORM. Ce guide réunit ce qu'il faut savoir pour lancer les tests,
respecter les conventions du code et publier une version.

## Prérequis

- **Lua 5.4** (l'interpréteur `lua` dans le `PATH`). Le code tourne sous FiveM, mais les tests se
  lancent hors du jeu, avec un Lua standard.
- **luacheck 1.2.0**, la version utilisée par la CI :

  ```bash
  luarocks install luacheck 1.2.0
  ```

- **Bun** pour le pilote (`driver/`) et la documentation (`docs/`). N'utilise ni npm, ni npx, ni
  pnpm, ni yarn. Node 22 ne sert que de runtime aux tests du bundle.
- **Docker**, pour les bases de test du pilote (MySQL, MariaDB, PostgreSQL) :
  `driver/tests/docker/up.sh`.

## Lancer les tests et le lint

Toutes les commandes se lancent **depuis la racine du dépôt** : les `require` des suites partent
de là.

```bash
# Toutes les suites, comme la CI
for f in tests/test_*.lua; do lua "$f" || echo "FAIL $f"; done

# Une seule suite
lua tests/test_core_builder.lua

# Lint
luacheck .
```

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
bun run typecheck && bun run lint && bun run test
bun run build                 # deux builds successifs donnent le même fichier
bun run test:integration      # bases Docker démarrées par tests/docker/up.sh
bun run test:conformance
bun run test:hostname         # TLS par nom DNS, pilote lancé dans un conteneur sur le réseau Docker
```

Sans Lua local, `sh scripts/lua-tests.sh` lance les suites Lua dans l'image épinglée par digest
(`driver/tests/docker/compose.yml`, profil `tools`). Le fuzz nocturne affiche sa graine :
`ORVEX_FUZZ_SEED=<graine> ORVEX_FUZZ_RUNS=1000000 bun test tests/unit/fuzz` rejoue un échec.

Aucune dépendance d'exécution n'entre dans le bundle (`mysql2` et `pg` ne servent que d'oracles de
test), et la cryptographie passe uniquement par `node:crypto`.

## Documentation

Le site de documentation (Docusaurus) est dans `docs/`. On écrit **en français d'abord**
(`docs/docs/`), puis la version anglaise (`docs/i18n/en/docusaurus-plugin-content-docs/current/`)
avec exactement la même structure de titres `##` / `###`.

```bash
cd docs
bun ci
bun run check:i18n   # même structure de titres en FR et en EN
bun run typecheck
bun run build
bun run start        # serveur local
```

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
5. Poser le tag `vX.Y.Z` sur ce commit et le pousser.

Le workflow `release.yml` refuse un tag qui ne pointe pas sur un commit de `main`, une version
de `fxmanifest.lua` différente du tag, un `CHANGELOG.md` sans section `## [X.Y.Z]` datée, ou une
section `## [Non publié]` qui n'est pas vide sur le commit tagué (`tests/test_release.lua`, lancé
avec le nom du tag). Entre deux versions, y compris pendant une bêta, les nouvelles entrées vont
dans `[Non publié]` sans toucher à la version du manifeste.
