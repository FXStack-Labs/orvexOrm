# Ajouts prévus pour 2.1 : recette sur FXServer

Recette des ajouts listés sous « Non publié » dans le CHANGELOG, jouée le 18 et le 19 décembre 2026 sur un FXServer en mode RedM (`gamename rdr3`). Un premier passage a porté sur le commit `e567a8f`, plus la ressource de test `j13-consumer`. Après les corrections de la revue de code, tout a été rejoué le 19 décembre sur le commit `10fb1b3` (`main`) : les tableaux ci-dessous donnent les résultats de ce second passage. Les nouveautés passent sur les trois bases, et la recette RC de la section 13 de [CHECKLIST.md](CHECKLIST.md) ne régresse pas. Un seul point n'a pas pu être joué en conditions réelles : l'arrêt annoncé par txAdmin (section 4).

## 1. Montage

Le montage est le même que pour [la recette RedM de la rc.2](RESULTS-redm-2.0.0-rc.2.md) :

- artefact FXServer Linux build 38435 ;
- `orvexorm` installé depuis `git archive HEAD`, avec un bundle d'empreinte `sha256 dd480b97…58569162` (`38b25a2e…b3984323` au premier passage) ;
- bases lancées par `driver/tests/docker/up.sh mysql84 mariadb104 postgres17`.

Quatre éléments ont été ajoutés pour cette recette :

- la ressource `orvex-j13-consumer` ;
- la ressource `orvex-j13-spoof` (`tests/fivem/j13-spoof`), qui déclenche un faux `txAdmin:events:serverShuttingDown` avec la commande `orvexj13spoof`. Au premier passage, c'était une ressource jetable, `fakemon`, qui envoyait le même événement ;
- la ligne `set orvex_large_result_rows 2000` dans `server.cfg` ;
- toujours `set orvex_slow_query_ms 200`.

## 2. Résultats des nouveautés

| Contrôle | MySQL 8.4.13 | MariaDB 10.4.34 | PostgreSQL 17.12 |
|---|---|---|---|
| `orvexj13` : `rawSingle`, `rawScalar`, `orderByRaw`, `keyBy`, `pluckKeyed`, `ping()`, `stats()` par ressource, événement `orvexorm:error`, requête lente découpée, `retries` après un deadlock | 12/12 | 12/12 | 12/12 |
| `orvexorm debug add orvex-j13-consumer`, puis `orvexj13 debug on` ; `orvexorm debug clear`, puis `orvexj13 debug off` | 1/1, 1/1 | 1/1, 1/1 | 1/1, 1/1 |
| `orvexorm status` : jeu sur la première ligne, temps base par ressource | `game rdr3`, OK | `game rdr3`, OK | `game rdr3`, OK |
| `orvexbig 2001` avec `orvex_large_result_rows 2000` | avertissement affiché | idem | idem |
| `GET /orvexorm/api/queries` (Studio lancé) avec / sans jeton | entrées présentes / 403 | idem | idem |
| `profiler record`, puis `orvexj13`, puis `profiler saveJSON` | scopes `orvexorm:sql`, `orvexorm:hydrate`, `orvexorm:cache` présents | idem | idem |
| Faux arrêt annoncé par `orvexj13spoof`, puis `orvexj13 shutdown spoofed` | rappel non lancé (1/1) | idem | idem |
| `SCRIPT ERROR` | 0 | 0 | 0 |

Quelques détails relevés en cours de route :

- **Requête lente.** Sur PostgreSQL, un `pg_sleep(0.4)` donne `durationMs 403`, `dbMs 402.8`, `poolWaitMs 0`, `bridgeMs 0.2` et `resource "orvex-j13-consumer"`. La valeur du paramètre n'apparaît pas.
- **Événement `orvexorm:error`.** Il ne porte que `code`, `resource`, `durationMs` et `retryable`. Pour une colonne inconnue, le code vaut `UNDEFINED_COLUMN`, sans le SQL ni le paramètre.
- **Deadlock.** Deux transactions prennent deux lignes dans l'ordre inverse. Il y a 3 tentatives en tout, les deux transactions réussissent et la somme finale est exacte sur les trois bases. Sur MySQL et MariaDB, `SUM()` revient en texte (un `DECIMAL`) : le test compare sa valeur numérique.
- **Journal du Studio.** Le SQL est coupé à 300 caractères suivis de `...`. La valeur sentinelle passée en paramètre n'apparaît dans aucune entrée.
- **Premier essai.** Il avait donné 9/12 sur PostgreSQL. Les trois échecs venaient du test lui-même, qui appelait `orderByRaw` et `keyBy` sur le modèle au lieu de `query()`. Le code de l'ORM n'a pas été modifié.

## 3. Non-régression : recette RC de la section 13

| Contrôle | MySQL 8.4.13 | MariaDB 10.4.34 | PostgreSQL 17.12 |
|---|---|---|---|
| Contrôle J8 « à froid » | OK | OK | OK |
| `orvexj7` / `orvexj8` / `orvexj9` / `orvexj10` / `orvexj12` | 16/16, 7/7, 15/15, 10/10, 6/6 | idem | idem |
| `orvexaudit` | 8 OK, 0 échec | idem | idem |
| `orvexbig 1000 5000 10000 10001` | 3 lectures, puis `RESULT_TOO_LARGE` | idem | idem |
| `orvexj11` + `studio-check.js` | 42 OK, `ALL OK` | idem | idem |
| `GET /orvexorm/api/connection` avec / sans jeton | 200 / 403 | idem | idem |
| Connexions avant / après 20 `restart orvexorm` | 10 / 1 | 10 / 1 | 10 / 1 |
| `orvexj7` après les redémarrages | 16/16 | 16/16 | 16/16 |
| Lignes `loaded — ready`, `SCRIPT ERROR` | 21, 0 | 21, 0 | 21, 0 |
| Connexions après `quit` | 0 (1 au bout de 15 s, voir plus bas) | 0 | 0 |

Au second passage, sur MySQL, une connexion était encore ouverte 15 s après `quit`, et le serveur tenait toujours le port 30130 : le FXServer suivant n'a pas pu démarrer. La connexion s'est fermée quand le processus s'est terminé (0 au contrôle suivant). Le script de recette attend désormais que le port soit libre avant de relancer un serveur ; les régressions MariaDB et PostgreSQL ont été rejouées ainsi.

## 4. Non couvert

- **`ORM.onShutdown` avec un vrai txAdmin.** FXServer réserve le nom `monitor` à la ressource de txAdmin : une ressource de test portant ce nom démarre, mais son script ne se charge pas. Le cas positif n'a donc pas été joué. Ce qui a été vérifié à la place :
  - dans le txAdmin fourni avec l'artefact (`citizen/system_resources/monitor/resource/sv_main.lua`), la commande `txaEvent` déclenche `TriggerEvent('txAdmin:events:' .. eventName, eventData)` depuis la ressource `monitor` ;
  - `docs/events.md` décrit `delay` en millisecondes, ce qui correspond à ce que l'ORM attend ;
  - une autre ressource qui déclenche le même événement ne lance pas le rappel.
- **Page des réglages de projet FxDK** (`convar_category`) : non ouverte.
- **Page « Query log » du Studio dans un navigateur** : seule l'API a été appelée.
- **Recette txAdmin** (`download_file` + `unzip`, mot de passe non encodé) : non jouée.
- Comme pour la recette RedM de la rc.2 : TLS distant, autres versions de bases, Windows, joueur réel.
