# Checklist FXServer : recette d'une RC (et historique des jalons)

Ce dossier sert aux vérifications manuelles sur un vrai FXServer : la recette de chaque préversion `2.0.0-rc.N` (section 13, à rejouer par quelqu'un d'autre que l'auteur), et l'historique des jalons du plan 2.0 (J0 et spike S1 en sections 1 à 7, J4 à J12 ensuite). Ni la ressource `orvexorm` ni la CI Lua ne le chargent : la CI ne lance que `tests/test_*.lua`.

Résultats de la dernière recette : [RESULTS-2.0.0-rc.1.md](RESULTS-2.0.0-rc.1.md). Chaque RC ajoute son propre fichier `RESULTS-<version>.md`, sur le même modèle.

| Dossier | Ressource | Rôle |
|---|---|---|
| `spike-bridge/` | `orvex-spike` | Exports JS, enregistrés par `globalThis.exports` comme le bundle du pilote : `echo`, `echoAsync`, `inspect`, `make`, `describeKind`, `delayed`, `fail`, `throwSync`, `big`, `whoami`, `whoamiSelf`, `socketLog` |
| `spike-probe/` | `orvex-spike-probe` | Sonde Lua, commande console `orvexspike` |
| `j0-consumer/` | `orvex-j0-consumer` | Consommateur via `@orvexorm/lib/import.lua`, commande console `orvexj0` |
| `j4-consumer/` | `orvex-j4-consumer` | Critères J4 avec une vraie base, commande console `orvexj4` (section 8) |
| `j4-bench/` | `orvex-j4-bench` | Banc comparé à oxmysql (MySQL seulement, oxmysql démarré à côté), commande console `orvexbench N` (section 8) |
| `j5-consumer/` | `orvex-j5-consumer` | Critères J5 sur PostgreSQL, commande console `orvexj5` (section 9) |
| `j6-consumer/` | `orvex-j6-consumer` | Couche Dialect sur une vraie base, commande console `orvexj6` (section 10) |
| `j7-consumer/` | `orvex-j7-consumer` | ORM complet par le dialecte (modèles, builder, relations, upsert, transactions), commande console `orvexj7` (16 contrôles, section 13) |
| `j8-consumer/` | `orvex-j8-consumer` | DDL, migrations et introspection, contrôle « à froid » au démarrage puis commande console `orvexj8` (section 13) |
| `j9-consumer/` | `orvex-j9-consumer` | Bascule sur le pilote intégré (adapter par défaut), commande console `orvexj9` (15 contrôles), `orvexj9 load`, `orvexj9 hang`, `orvexj9 conns` ; `set orvex_j9_boot 1` migre au démarrage (section 11) |
| `j10-consumer/` | `orvex-j10-consumer` | Transactions interactives, commande console `orvexj10` (10 contrôles), `orvexj10 hold` et `orvexj10 holdsleep` (section 13) |
| `j10-observer/` | `orvex-j10-observer` | Observe les verrous pendant l'arrêt d'un consommateur, commande console `orvexj10watch` (section 13) |
| `j10-spoof/` | `orvex-j10-spoof` | Déclenche un faux `onResourceStop` par `TriggerEvent`, qui ne doit rien changer, commande console `orvexj10spoof` (section 13) |
| `j11-studio/` | `orvex-j11-studio` | API du Studio sur les trois bases, commande console `orvexj11` (42 contrôles, section 13) |
| `j12-consumer/` | `orvex-j12-consumer` | Durcissement : requêtes lentes, `stats()`, journaux sans texte du serveur, commande console `orvexj12` (section 12) |
| `j13-consumer/` | `orvex-j13-consumer` | Ajouts 2.1 : `rawSingle` / `rawScalar`, `orderByRaw`, `keyBy` / `pluckKeyed`, `stats()` / `ping()`, événement `orvexorm:error`, découpage des requêtes lentes, `retries` après un deadlock, commande console `orvexj13` (12 contrôles), `orvexj13 debug on\|off` et `orvexj13 shutdown spoofed` (section 13) |
| `j13-spoof/` | `orvex-j13-spoof` | Déclenche un faux `txAdmin:events:serverShuttingDown` par `TriggerEvent`, qui ne doit pas lancer les rappels `ORM.onShutdown`, commande console `orvexj13spoof` (section 13) |
| `audit-consumer/` | `orvex-audit-consumer` | Corrections de l'audit de consolidation de décembre 2026 vues d'un consommateur, commande console `orvexaudit` (8 contrôles, section 13) |
| `big-bench/` | `orvex-big-bench` | Gros résultats et `maxRows`, commande console `orvexbig 1000 5000 10000 10001` (section 13) |
| `rollback-1.3.0/` | `orvex-rollback-trial` | Essai du retour 2.0 → 1.3.0 (guide de migration, section 12), commandes console `rbt_setup`, `rbt_migrate`, `rbt_check`, `rbt_write13`, `rbt_rollback` ([RESULTS-2.0.0-rc.1.md](RESULTS-2.0.0-rc.1.md), 4.6) |
| `spec/` | — | Tests des fonctions pures de la sonde et du pont (hors serveur) |

## 1. Prérequis

- Artefact FXServer **12913 ou plus récent** : `orvex-spike` le déclare avec `dependencies { '/server:12913' }` et refuse de démarrer sur un artefact plus ancien.
- Node 22 dans l'artefact (`node_version '22'`). Au démarrage, la ligne `[orvex-spike] loaded, Node 22.x` le confirme.
- Un accès à la console du serveur (ou à la console txAdmin). Les commandes ne répondent qu'à la console.

## 2. Installation

Le nom d'une ressource FiveM est celui de son dossier. Copiez (ou liez) les dossiers sous ces noms exacts :

```bash
# depuis la racine du dépôt, RESOURCES = dossier resources du serveur
mkdir -p "$RESOURCES/[orvex-test]"
cp -r tests/fivem/spike-bridge "$RESOURCES/[orvex-test]/orvex-spike"
cp -r tests/fivem/spike-probe  "$RESOURCES/[orvex-test]/orvex-spike-probe"
cp -r tests/fivem/j0-consumer  "$RESOURCES/[orvex-test]/orvex-j0-consumer"
```

Le dossier `orvexorm` doit lui aussi s'appeler `orvexorm`.

Lignes à ajouter dans `server.cfg`, dans cet ordre :

```cfg
ensure orvexorm
ensure orvex-spike
ensure orvex-spike-probe
ensure orvex-j0-consumer
```

## 3. Critères d'acceptation J0

1. **Version** : au `ensure orvexorm`, la console affiche la version de `fxmanifest.lua` (`2.0.0-dev` pendant le développement).
   - Résultat : ☐ OK ☐ ÉCHEC, ligne affichée : `…`
2. **Consommateur** : tapez `orvexj0`. La ressource, chargée via `@orvexorm/lib/import.lua`, appelle `exports.orvexorm:ping()` dans un thread et doit afficher :

   ```text
   [orvex-j0-consumer] OrvexORM chargé via import.lua : true
   [orvex-j0-consumer] exports.orvexorm:ping() -> {ok=true, value={latencyMs=…}}
   [orvex-j0-consumer] critère J0 : OK
   ```

   - Résultat : ☐ OK ☐ ÉCHEC, lignes affichées : `…`
3. **Pas de `.js` exécuté chez le consommateur** : aucune erreur Lua du type `unexpected symbol` sur `dist/orvex-driver.js` au démarrage de `orvex-j0-consumer` (garde-fou `isLibraryScript` de `lib/import.lua`).
   - Résultat : ☐ OK ☐ ÉCHEC

## 4. Spike S1 : la matrice

Tapez `orvexspike` dans la console. La sonde tourne dans un `CreateThread` et affiche un rapport en markdown, entre `<!-- orvexspike : début du rapport S1 -->` et `<!-- orvexspike : fin du rapport S1 -->`. Copiez tout le bloc tel quel.

Le rapport contient trois parties.

**Matrice**, une ligne par cas, colonnes `cas | envoyé | vu côté JS | reçu | type Lua` :

- `envoyé` : la valeur écrite côté Lua (ou l'appel fait) ;
- `vu côté JS` : la description de la valeur reçue par JS (`inspect`), ou de la valeur construite par JS (`describeKind`) ;
- `reçu` : la valeur revenue côté Lua, décrite exactement (entiers en entier, flottants sur 17 chiffres, `-0.0`, `nan`, `inf`, chaînes non imprimables en hexadécimal, `meta` si la table a une métatable) ;
- `type Lua` : `integer`, `float`, `string`, `table (empty)`, `table (array n)`, `table (map n keys)`, ou `erreur (type)`.

Cas couverts :

- depuis Lua : `{}` vide, table à trous `{1, nil, 3}` et `{[1]=1, [3]=3}`, `nil` en fin de table, table mixte, map à clés `"1"`, `"2"`, `math.maxinteger`, `math.mininteger`, 2^53+1 (entier), 2^53 (flottant), `-0.0`, `NaN`, `inf`, `-inf`, chaîne non UTF-8, chaîne avec `\0`, UTF-8 valide, `ORM.NULL` (table vide à métatable), booléen, table imbriquée ;
- depuis JS : `Date`, `BigInt` (petit et 2^63-1), `Buffer`, `Uint8Array`, `undefined`, `null`, tableaux avec `undefined`, `null` ou un trou, objet avec `undefined`, `-0`, `NaN`, `Infinity`, 2^53+2, `0.1`, `1.0`, surrogate isolé, `Map`, `[]`, `{}` ;
- comportements : 50 000 lignes (durée et mémoire Lua), promesse rejetée, `throw` synchrone, promesse résolue, `GetInvokingResource()` depuis une autre ressource (`whoami`) et depuis la ressource elle-même (`whoamiSelf`), `console.log` depuis un callback socket.

**echo vs echoAsync** : les cas Lua dont la valeur diffère quand elle revient par une promesse résolue plutôt que par un retour synchrone. `- aucune` si tout est identique.

**Latence** : 1 000 appels pour chaque export (`echo` synchrone, `echoAsync` par promesse, et `luaEcho`, un export Lua de la sonde qui sert de référence), avec moyenne, p95, min et max en millisecondes. La ligne `Horloge` indique la source : `os.nanotime` attendu sur FXServer ; si elle affiche `os.clock`, les temps sont des temps CPU et ne valent pas grand-chose.

Pendant le rapport, la console doit aussi afficher `[orvex-spike] console.log from a socket callback: pong`. Notez si cette ligne apparaît.

## 5. Spike S1 : tests manuels

### 5.1 Redémarrage pendant une attente

1. Tapez `orvexspike pending`. La sonde appelle `delayed(10000)` et l'affiche.
2. Dans les 10 secondes, tapez `restart orvex-spike`.
3. Notez dans l'ordre les lignes affichées :
   - `[orvex-spike] onResourceStop: N pending promise(s), awaiting 500 ms` ;
   - `[orvex-spike] onResourceStop: await finished …` (présente ou absente : le handler `async` va-t-il jusqu'au bout ?) ;
   - `[orvex-spike-probe] onResourceStop observé pour …` : la sonde, qui dépend de `orvex-spike`, est-elle arrêtée avec elle ?
   - `[orvex-spike-probe] delayed rendu après … ms` : le thread reprend-il, avec une erreur ou une valeur, ou reste-t-il bloqué pour toujours ?
4. Si la sonde a été arrêtée, relancez-la : `ensure orvex-spike-probe`.

### 5.2 Arrêt simple

Tapez `restart orvex-spike` sans attente en cours et notez si la ligne `await finished` apparaît.

### 5.3 Limites du spike

- « `GetInvokingResource()` depuis `orvexorm` » et « `restart orvexorm` pendant un `Citizen.Await` » sont approchés ici avec `orvex-spike` (`whoamiSelf` et le test 5.1). Il faudra les refaire sur `orvexorm` dès que le pilote expose ses premiers exports.
- La latence compare le pont JS à un export Lua équivalent dans les mêmes conditions. Le critère J0 est relatif : le pont ne doit pas être plus lent qu'un export `echo` équivalent.

## 6. Ce qu'il faut renvoyer

1. La version exacte de l'artefact (`version` dans la console) et l'OS (Windows ou Linux).
2. Le bloc complet entre les deux commentaires `orvexspike`, sans retouche.
3. Les lignes notées aux tests 5.1 et 5.2, dans l'ordre d'affichage.
4. Le résultat des trois critères J0 (section 3), avec les lignes affichées.
5. Toute erreur ou tout avertissement de la console au démarrage des quatre ressources.

Ces résultats servent à écrire `driver/src/fivem/params.ts` et les conversions du pilote (plan 2.0, §2.4 et §3.4) : chaque cas surprenant doit y apparaître.

## 7. Tests hors serveur

Les fonctions pures de la sonde et du pont se testent sans FXServer :

```bash
# Lua (description des valeurs, tableau markdown, statistiques, matrice)
sh scripts/lua-tests.sh tests/fivem/spec/report_spec.lua

# JS (description des valeurs, valeurs JS, lignes, délais)
bun test tests/fivem/spec

# Biome, avec la configuration de ce dossier
cd tests/fivem && ../../driver/node_modules/.bin/biome check .
```

## 8. Jalon J4 : pool, exports et contrat Lua

Il faut une base MySQL ou MariaDB joignable. Avec les bases de test du pilote (`driver/tests/docker/up.sh`), `server.cfg` contient :

```cfg
set orvex_connection_string "mysql://orvex_sha2:sha2-secret@127.0.0.1:33084/orvex_test"
ensure orvexorm
ensure orvex-j4-consumer
```

`orvex-j4-consumer` ne déclare pas `dependency 'orvexorm'`, exprès : avec cette ligne, `stop orvexorm` arrêterait d'abord le consommateur et le test 3 ne prouverait rien.

1. **`orvexj4`** : la console doit finir par `critères J4 : 7/7 OK`. Les sept lignes couvrent `ORM.ready()`, 10 threads × 1 000 requêtes avec le pool revenu au repos, un `batch` qui échoue à la 3e requête (`index=3`, aucune ligne écrite), une erreur typée (`SYNTAX_ERROR`), `QUERY_TIMEOUT`, les types (BIGINT au-delà de 2^53, BLOB, NULL) et un modèle complet via `OrvexAdapter.new(OrvexDriver.new())`.
2. **20 redémarrages** : tapez 20 fois `restart orvexorm`, puis `ensure orvex-j4-consumer` et `orvexj4`. Sur la base, `SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE USER = 'orvex_sha2'` ne doit pas dépasser 11 (10 connexions du pool et la connexion annexe de `KILL QUERY`).
3. **Arrêt pendant un appel** : `orvexj4 hang` lance un `SELECT SLEEP(30)`. Tapez `stop orvexorm` pendant l'attente : la ligne `après … ms : DRIVER_UNRESPONSIVE` doit s'afficher aussitôt, sans attendre la fin de la requête.

Résultats du 2026-11-21 (FXServer 38435 Linux, Node 22.23.4, MySQL 8.4.13) :

| Critère | Résultat |
|---|---|
| `orvexj4` | 7/7 OK ; 10 000 requêtes en 3,3 à 4,2 s, pool à `open=10 busy=0 waiting=0` |
| 20 `restart orvexorm` | 11 connexions après les redémarrages et un nouveau `orvexj4`, 0 après `quit` |
| `stop orvexorm` pendant un `SLEEP(30)` | `DRIVER_UNRESPONSIVE` au moment de l'arrêt |

### Mesures complémentaires

Elles utilisent deux ressources de test de plus : `orvex-j4-consumer` porte aussi `lag.js` (commande `orvexlag`) et `boot.lua`, et `orvex-j4-bench` (dans `tests/fivem/j4-bench`) compare le même travail via le pilote intégré et via oxmysql. Pour le banc, `server.cfg` ajoute oxmysql avec une taille de pool identique :

```cfg
set mysql_connection_string "mysql://orvex_sha2:sha2-secret@127.0.0.1:33084/orvex_test?connectionLimit=10"
ensure oxmysql
ensure orvexorm
ensure orvex-j4-consumer
ensure orvex-j4-bench
```

4. **Retard de l'event loop** : `orvexlag start`, `orvexj4 load`, puis `orvexlag stop` une fois la ligne `OK` affichée. Faites d'abord la même mesure au repos (`orvexlag start`, 10 s, `orvexlag stop`). `monitorEventLoopDelay` ne relève rien sous FXServer : la boucle de Node y est pompée par le tick du serveur (50 ms au repos). `lag.js` mesure donc le retard d'un minuteur de 1 ms, et seul l'écart avec la mesure au repos compte.
5. **Banc comparé à oxmysql** : `orvexbench 6`. Dix threads enchaînent `create`, `update`, `find` et un `SELECT` brut, 200 fois chacun, via `OrvexAdapter.new(OrvexDriver.new())` puis via oxmysql (`@oxmysql/lib/MySQL.lua`, appelé par un petit pilote de référence défini dans `bench.lua`, puisque l'ORM n'a plus de pilote oxmysql depuis J9), dans un ordre qui alterne à chaque tour. La dernière ligne donne le rapport, qui doit rester ≤ 1,10. Pour 20 ms de latence, la base passe par un relais TCP dans un conteneur avec `tc qdisc add dev eth0 root netem delay 10ms` (10 ms à chaque passage, soit +21 ms d'aller-retour mesurés) ; les deux convars visent ce relais. N'utilisez pas `socat` comme relais : avec dix connexions ouvertes en même temps, il en coupe certaines pendant la poignée de main (oxmysql reste alors bloqué).
6. **Base démarrée 30 s après `orvexorm`** : `set orvex_j4_boot_migrate 1` et une chaîne de connexion vers un port encore fermé, ouvert 30 s après le lancement du serveur (relais TCP vers la base). Au démarrage, la ressource appelle `ORM.ready()`, applique une migration, puis l'annule. La console doit afficher `boot : base prête après … ms, 1 migration(s) appliquée(s)`.

Résultats du 2026-11-21 (même serveur, MySQL 8.4.13 en conteneur, WSL2) :

| Critère | Résultat |
|---|---|
| Retard au repos (référence) | p50 49,2 ms, p99 50,1 ms ; un arrêt de 900 ms toutes les 32 s environ, présent sans aucune charge (FXServer lui-même) |
| Retard sous `orvexj4 load`, en local | 10 000 requêtes en 4,4 s ; p99 60,5 ms, max 86,9 ms, soit **+10 ms au p99 et +37 ms au max** au-delà du tick |
| Retard sous `orvexj4 load`, +21 ms d'aller-retour | 10 000 requêtes en 22,3 s ; p99 57,9 ms (+8 ms) ; seul retard > 100 ms : l'arrêt périodique de 900 ms du serveur |
| Banc en local, 6 tours | orvexorm 22 561 ms, oxmysql 20 629 ms : rapport **1,094** (un premier passage de 3 tours a donné 1,106) |
| Banc avec +21 ms d'aller-retour, 4 tours | orvexorm 79 869 ms, oxmysql 76 583 ms : rapport **1,042** |
| Base ouverte 29 s après le serveur | `ORM.ready()` aboutit après 36,4 s, la migration passe puis est annulée |
| Keepalive face à un pair muet (Node 22.23, Linux, paquets bloqués par iptables) | `CONNECTION_LOST` (ETIMEDOUT) après 39,6 s : 30 s de délai puis 10 sondes à 1 s d'intervalle (réglage de libuv) |

Ce qui reste ouvert, donc J4 n'est pas clos :

- le critère « lag p99 < 5 ms » n'est pas atteint tel quel : la mesure sous FXServer inclut le tick du serveur et le travail Lua des dix threads, et l'écart au p99 est de 8 à 10 ms. Le max (+37 ms) reste sous 50 ms. Il faut décider si le critère porte sur cet écart ou sur la seule boucle de Node, qui ne se mesure pas séparément sous FXServer ;
- le banc local est à la limite (1,094 et 1,106 selon le passage) : les temps d'orvexorm varient d'un tour à l'autre (3,2 à 4,0 s pour un même travail), ceux d'oxmysql non (3,4 à 3,5 s). La cause n'est pas identifiée ; les mêmes écarts existaient avant les corrections de la revue (3,3 à 4,2 s pour 10 000 requêtes).

## 9. Jalon J5 : PostgreSQL

Bases de test : `driver/tests/docker/up.sh` démarre aussi `postgres14` (port local 35414) et `postgres17` (port local 35417). Dans `server.cfg` :

```cfg
set orvex_connection_string "postgres://orvex_scram:scram-secret@127.0.0.1:35417/orvex_test"
ensure orvexorm
ensure orvex-j5-consumer
```

Tapez `orvexj5` dans la console. Les six lignes doivent finir en `OK` : `ORM.ready()` avec le dialecte `postgres`, 10 threads × 200 requêtes avec le pool au repos, le lot qui échoue à sa 3e requête (`index=3`, aucune ligne écrite), l'erreur typée, `QUERY_TIMEOUT` sur `pg_sleep(3)` suivi d'une requête qui passe, et les types (`bigint`, `bytea`, opérateur `??`, `bool`, `timestamptz`, `NULL`, `RETURNING`). Après `restart orvexorm`, `ensure orvex-j5-consumer` puis `orvexj5` donnent le même résultat. Une fois le serveur arrêté, `SELECT count(*) FROM pg_stat_activity WHERE application_name = 'orvexorm'` doit renvoyer 0.

Le modèle (`ORM.model`) écrit encore du SQL MySQL jusqu'au jalon J7 : il n'est pas testé ici.

## 10. Jalon J6 : couche Dialect

La ressource prend le dialecte du serveur (`ORM.ready()`, puis `Adapter:useServer`) et exécute son SQL pour de bon : `CREATE TABLE` et ses index, upsert (avec `RETURNING` sur PostgreSQL), égalité et `LIKE` insensibles à la casse, pagination avec l'ordre des `NULL`, paramètre casté, introspection normalisée, `ALTER TABLE` avec renommage, table de suivi des migrations. Elle crée puis supprime la table `orvex_j6_items`.

```cfg
set orvex_connection_string "mariadb://root:orvex-root@127.0.0.1:33104/orvex_test"
ensure orvexorm
ensure orvex-j6-consumer
```

Tapez `orvexj6` dans la console : les sept lignes doivent finir en `OK`, puis `critère J6 : OK (7/7)`. À refaire avec MySQL 8.4 (port 33084), PostgreSQL 14 et 17 (ports 35414 et 35417, utilisateur `orvex_scram`, jamais le superutilisateur `postgres` : une table `orvex_migrations` qui lui appartient bloque ensuite les autres utilisateurs de test, qui ne peuvent ni la modifier ni la supprimer). Sur MariaDB 10.4, la ligne du renommage indique `1 différée(s)` : la définition de la colonne est relue avant le `CHANGE COLUMN`.

Résultat du 2026-11-21 (FXServer 38435) : 7/7 sur MySQL 8.4.13, MariaDB 10.4.34, PostgreSQL 14 et 17.

## 11. Jalon J9 : bascule

Depuis J9, l'ORM n'a plus que son propre pilote. La ressource `orvex-j9-consumer` (dans `tests/fivem/j9-consumer`) passe par `import.lua` et l'adapter par défaut, sans `ORM.setAdapter`. Retirez le dossier `oxmysql` des ressources pour ce test : la première ligne vérifie qu'il n'est pas démarré et qu'aucune globale `MySQL` n'existe.

```cfg
set orvex_connection_string "mariadb://root:orvex-root@127.0.0.1:33104/orvex_test"
ensure orvexorm
ensure orvex-j9-consumer
```

Tapez `orvexj9` dans la console : les quinze lignes doivent finir en `OK`, puis `critère J9 : OK (15/15)`. Elles couvrent `ORM.ready()`, une migration, `create`, `find`, `update` qui compte les lignes trouvées (1 même sans changement de valeur), l'erreur `UNIQUE_VIOLATION`, `ORM.binary`, le SQL brut, l'id d'un `INSERT` brut (avec `RETURNING` sur PostgreSQL), `ORM.transaction` réussie puis en échec (`false, false, "query 2 failed: …"`, rien d'écrit), 10 threads × 100 opérations avec le pool au repos, et le rollback de la migration. À refaire sur MySQL 8.0 et 8.4 (ports 33080 et 33084, `orvex_sha2`), MariaDB 11.4 (port 33114), PostgreSQL 14 et 17 (ports 35414 et 35417, `orvex_scram`). Puis `restart orvexorm`, `ensure orvex-j9-consumer` et `orvexj9` : même résultat.

Résultat du 2026-11-22, avant la revue J9 qui a porté la consigne à 15 contrôles (FXServer 38435, sans oxmysql) : 14/14 sur MySQL 8.0.46 et 8.4.13, MariaDB 10.4.34 et 11.4.13, PostgreSQL 14.25 et 17.10, et de nouveau 14/14 après `restart orvexorm` sur MySQL 8.4.

`orvex-j9-consumer` ne déclare pas `dependencies { 'orvexorm' }`, exprès (même raison qu'en section 8) : `server.cfg` doit lancer `orvexorm` avant lui. Les critères runtime de J4 se rejouent avec l'ORM complet et l'adapter par défaut :

1. **Charge et lag** : ajoutez `ensure orvex-j4-consumer` (pour `orvexlag`), puis `orvexlag start`, 10 s, `orvexlag stop` (référence au repos), et `orvexlag start`, `orvexj9 load`, `orvexlag stop`. `orvexj9 load` lance 10 threads × 1 000 lectures de modèle et vérifie que le pool revient au repos.
2. **20 redémarrages** : `orvexj9 conns` affiche les connexions de l'utilisateur de la base. Après 20 `restart orvexorm`, le nombre ne doit pas dépasser la taille du pool plus une.
3. **Arrêt pendant un appel** : `orvexj9 hang` lance un `ORM.raw` qui dort 30 s ; tapez `stop orvexorm` : la ligne `hang : après … ms : DRIVER_UNRESPONSIVE` doit s'afficher aussitôt.
4. **Base démarrée 30 s après le serveur** : `set orvex_j9_boot 1` avant `ensure orvexorm`, base arrêtée au lancement puis démarrée 30 s plus tard. La console doit afficher `boot : base prête après … ms, 1 migration(s) appliquée(s), 1 annulée(s)`.
5. **Banc comparé à oxmysql** : comme en section 8 (`orvexbench 6`).

Résultats du 2026-11-22, après la revue J9 :

| Critère | Résultat |
|---|---|
| `orvexj9` | 15/15 sur MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17 |
| `orvexj9 load` | 10 000 lectures en 4,9 s (MySQL 8.4) et 5,0 s (PostgreSQL 17), pool à `open=10 busy=0 waiting=0` |
| Lag au repos, puis sous charge | repos p99 49,9 ms, max 50,1 ms ; MySQL 8.4 p99 59,1 ms, max 72,8 ms ; PostgreSQL 17 p99 62,3 ms, max 109,6 ms (un seul retard au-delà de 100 ms) |
| 20 `restart orvexorm` | 10 connexions avant, 1 après, 2 après `stop` puis `ensure orvexorm` (MySQL 8.4 et PostgreSQL 17) |
| `stop orvexorm` pendant `orvexj9 hang` | `DRIVER_UNRESPONSIVE` au moment de l'arrêt (MySQL 8.4 et PostgreSQL 17) |
| Base démarrée 30 s plus tard | prête après 31,2 s (PostgreSQL 17) et 44,3 s (MySQL 8.4, démarrage du conteneur compris), migration appliquée puis annulée |
| Banc en local, 6 tours (MySQL 8.4) | orvexorm 32 367 ms, oxmysql 29 468 ms : rapport 1,098 ; tours bruités (10 s pour les deux pilotes au 2e tour). Banc avec latence simulée non rejoué |

## 12. Jalon J12 : durcissement

### 12.1 Requêtes lentes, `stats()` et journaux

`orvex-j12-consumer` passe par `import.lua` et l'adapter par défaut. Dans `server.cfg` :

```cfg
set orvex_connection_string "mysql://orvex_sha2:sha2-secret@127.0.0.1:33084/orvex_test"
set orvex_slow_query_ms 200
ensure orvexorm
ensure orvex-j12-consumer
```

Tapez `orvexj12` : les six lignes doivent finir en `OK`, puis `critère J12 : OK (6/6)`. La ressource capte le journal de l'ORM (`OrvexLogger.setSink`) et vérifie qu'une requête de 0,5 s est journalisée comme lente, avec un extrait du SQL et sans son paramètre, qu'une requête rapide ne l'est pas, qu'une transaction en échec (`UNIQUE_VIOLATION`) journalise son code sans `dbMessage` ni la valeur en double, et que `stats()` donne `latency.queries` (au moins les 5 requêtes) et, sur MySQL et MariaDB, `statements` (au moins 4 succès du cache sur 5 requêtes identiques ; `nil` sur PostgreSQL).

### 12.2 Critères runtime de J4, rejoués

Mêmes commandes qu'en section 11 (`orvex-j9-consumer`, avec `orvex-j4-consumer` pour `orvexlag`), dans un seul passage du serveur : `orvexlag start`, 10 s, `orvexlag stop` ; `orvexlag start`, `orvexj9 load`, `orvexlag stop` ; `orvexj9 conns` ; 20 fois `restart orvexorm` (2 s d'écart) ; `ensure orvex-j9-consumer`, `orvexj9 load`, `orvexj9 conns` ; `orvexj9 hang` puis `stop orvexorm` 4 s plus tard. Après `quit`, le nombre de connexions de l'utilisateur est relu sur la base (`information_schema.PROCESSLIST` ou `pg_stat_activity`). Pour la base démarrée après le serveur : `set orvex_j9_boot 1`, chaîne de connexion vers `127.0.0.1:33291`, un relais TCP vers la base ouvert 30 s après le lancement.

### 12.3 Résultats du 2026-11-22

FXServer 38435 Linux, Node 22.23.4, bases de `driver/tests/docker` (images épinglées par empreinte), `set orvex_slow_query_ms 200`.

| Critère | MySQL 8.4.13 | PostgreSQL 17.10 | MariaDB 11.4.13 |
|---|---|---|---|
| `orvexj12` | 6/6 OK ; 506 ms journalisés, `statements` 5 succès, 3 échecs | 6/6 OK ; 506 ms journalisés, `statements` nil | 6/6 OK ; 506 ms journalisés, `statements` 5 succès, 3 échecs |
| `orvexj9 load`, 10 threads × 1 000 lectures | 6,1 s, puis 5,3 s après les redémarrages ; 0 échec, pool `open=10 busy=0 waiting=0` | 5,5 s, puis 4,9 s ; 0 échec, pool `open=10 busy=0 waiting=0` | — |
| Lag au repos, puis sous charge | repos p99 50,0 ms, max 50,1 ms ; charge p99 67,9 ms, max 87,4 ms | repos p99 50,1 ms, max 50,4 ms ; charge p99 62,1 ms, max 79,4 ms | — |
| 20 `restart orvexorm` | 10 connexions avant, 10 après les redémarrages et un nouveau `load` | 10 avant, 10 après | — |
| `stop orvexorm` pendant `orvexj9 hang` | `DRIVER_UNRESPONSIVE` au moment de l'arrêt (4 010 ms, arrêt tapé à 4 s) ; la ligne « slow query » de l'appel porte `failed` | idem (4 012 ms) | — |
| Connexions après `quit` | 1 aussitôt (le `SLEEP(30)` interrompu court encore sur le serveur), 0 vingt secondes plus tard | 1 aussitôt (`pg_sleep(30)`), 0 ensuite | — |
| Base ouverte 30 s après le serveur | `ORM.ready()` après 34,9 s, migration appliquée puis annulée | après 33,1 s, migration appliquée puis annulée | — |

Le critère J4 « lag p99 < 5 ms » reste ouvert, comme en section 8 : sous FXServer, la mesure inclut le tick du serveur et le travail Lua des dix threads (+18 ms au p99 sur MySQL 8.4, +12 ms sur PostgreSQL 17 ce jour-là, contre +9 et +12 ms en section 11). Le max reste sous 50 ms au-delà du tick.

### 12.4 Hors FXServer : redémarrage de la base sous charge

`bun run test:recovery` (dans `driver/`) redémarre MariaDB 11.4 puis PostgreSQL 17 (`docker compose restart`) pendant que huit boucles interrogent un pilote de quatre connexions. Résultat du 2026-11-22 : aucune erreur avant ; pendant le redémarrage, MariaDB 11.4 répond 0 `CONNECTION_LOST` et environ 2 950 `CONNECT_FAILED` (disjoncteur ouvert, échec immédiat), PostgreSQL 17 un seul `CONNECTION_LOST` et environ 2 990 `CONNECT_FAILED` ; la première requête passe dès que le conteneur est sain, sans redémarrer le pilote, puis aucune erreur. Deux lignes de journal par base (« database connection failed … », « database connection restored »), sans mot de passe ni paramètre.

### 12.5 Banc Lua (`tests/benchmark.lua`)

oxmysql n'est pas comparé ici (le banc FXServer de la section 8 le fait). `tests/benchmark.lua` mesure le coût côté Lua avec une base simulée : il a été lancé en alternance sur le tag `v1.3.0` et sur l'arbre J12, cinq passages chacun, même machine (Lua 5.4 en conteneur). Meilleur temps par opération, en ms :

| Opération | 1.3.0 | 2.0 (J12) | Rapport |
|---|---|---|---|
| `Model.find` (1 where) | 0,0078 | 0,0180 | ×2,31 |
| `Model.create` (3 champs) | 0,0065 | 0,0166 | ×2,55 |
| `Model.update` (classe, 1 champ) | 0,0060 | 0,0180 | ×3,00 |
| `Model.delete` (1 where) | 0,0042 | 0,0125 | ×2,98 |
| `Model.upsert` (3 champs) | 0,0061 | 0,0200 | ×3,28 |
| `Model.findAll` (10 lignes) | 0,0209 | 0,0351 | ×1,68 |
| `Model.findAll` (1 000 lignes) | 1,3469 | 1,3772 | ×1,02 |
| `findAll` 1 000 lignes + `include` hasMany | 3,5727 | 5,2076 | ×1,46 |
| `Model.find` (cache) | 0,0060 | 0,0110 | ×1,83 |
| Transaction (2 opérations) | 0,0153 | 0,0647 | ×4,23 |
| Builder complexe (3 where, join, tri, limit) | 0,0133 | 0,0269 | ×2,02 |

Le nombre d'allers-retours par opération est identique. Avant les deux corrections de J12 (colonnes nommées comme une méthode, binaires), `findAll` de 1 000 lignes était à ×1,21 et avec `include` à ×1,82. Le surcoût restant par requête (environ 0,01 ms : enveloppe du pont, contrôle des paramètres, lexer qui trouve les tables écrites pour le cache, dialecte) reste petit devant un aller-retour réel (0,3 à 1 ms en local, section 8), mais c'est la référence 2.0 à surveiller.

## 13. Recette d'une RC

À rejouer pour chaque `2.0.0-rc.N`, sur le commit qui sera tagué, puis à consigner dans `RESULTS-2.0.0-rc.N.md` (modèle : [RESULTS-2.0.0-rc.1.md](RESULTS-2.0.0-rc.1.md)). Avant de commencer, `ORVEX_RELEASE_TAG=v2.0.0-rc.N lua tests/test_release.lua` doit passer sur ce commit (voir `CONTRIBUTING.md`, « Publier une version »).

### 13.1 Montage

- FXServer **12913 ou plus récent** (la recette rc.1 : build 38435, Linux). Windows avec txAdmin et MariaDB de XAMPP restent à couvrir pendant la bêta (plan 2.0, §6.5).
- Bases : `bash driver/tests/docker/up.sh` démarre les sept serveurs de test (ports 33080, 33084, 33104, 33114, 33115, 35414, 35417 ; tableau dans `CONTRIBUTING.md`). `bash driver/tests/docker/down.sh` les arrête.
- `orvexorm` installé depuis l'arbre du commit (`git archive HEAD`, ou une copie sans `.git`, `node_modules`, `docs/build` ni `driver/coverage`), sous le nom de dossier `orvexorm`. Le bundle installé doit avoir l'empreinte du build (`sha256sum dist/orvex-driver.js`).
- Ressources de test copiées sous leur nom de ressource, par exemple :

```bash
mkdir -p "$RESOURCES/[orvex-test]"
for r in j7-consumer j8-consumer j9-consumer j10-consumer j10-observer j10-spoof j11-studio j12-consumer j13-consumer j13-spoof audit-consumer big-bench; do
  cp -r "tests/fivem/$r" "$RESOURCES/[orvex-test]/orvex-$r"
done
```

### 13.2 `server.cfg` par base

Une configuration par base, avec `set` (jamais `setr` ni `sets`, qui publieraient la chaîne et son mot de passe) :

```cfg
# MySQL 8.4 (même forme pour 8.0 sur 33080)
set orvex_connection_string "mysql://orvex_sha2:<mot de passe>@127.0.0.1:33084/orvex_test"
# MariaDB 10.4 (même forme pour 11.4 sur 33114)
set orvex_connection_string "mysql://orvex_native:<mot de passe>@127.0.0.1:33104/orvex_test"
# PostgreSQL 17 (même forme pour 14 sur 35414)
set orvex_connection_string "postgres://orvex_scram:<mot de passe>@127.0.0.1:35417/orvex_test"

# Attendus par orvexj12 (seuil des requêtes lentes) et par le Studio (orvexj11, 13.3)
set orvex_slow_query_ms 200
set orvex_studio_token "<64 caractères hexadécimaux tirés au hasard : openssl rand -hex 32>"
# Serveur de recette : ne pas l'annoncer à la liste publique
sv_master1 ""

ensure orvexorm
ensure orvex-j7-consumer
ensure orvex-j8-consumer
ensure orvex-j9-consumer
ensure orvex-j10-consumer
ensure orvex-j10-observer
ensure orvex-j10-spoof
ensure orvex-j11-studio
ensure orvex-j12-consumer
ensure orvex-j13-consumer
ensure orvex-j13-spoof
ensure orvex-audit-consumer
ensure orvex-big-bench
```

Les utilisateurs de test et leurs mots de passe sont créés par `driver/tests/docker/init/*.sql` ; le fichier de résultats cite les chaînes sans mot de passe. oxmysql n'est pas démarré.

### 13.3 Commandes et résultats attendus

| Commande console | Attendu |
|---|---|
| (démarrage) | `[OrvexORM] v2.0.0-rc.N loaded — ready to use`, aucun `SCRIPT ERROR` ; `orvex-j8-consumer` affiche son contrôle « à froid » |
| `orvexj7` | 16/16 |
| `orvexj8` | 7/7 (plus `token = exact_string` et `caseSensitiveUnique`) |
| `orvexj9` | 15/15 ; puis `orvexj9 conns` : pool au repos |
| `orvexj10` | 10/10 ; `orvexj10 hold` puis `orvexj10spoof` : la session survit ; `orvexj10watch` pendant `stop orvex-j10-consumer` : verrou libéré en moins d'une seconde |
| `orvexj11`, puis `orvexstudio`, puis depuis l'hôte `STUDIO_URL=http://127.0.0.1:<port>/orvexorm STUDIO_TOKEN=<jeton> bun tests/fivem/j11-studio/studio-check.js` | `fixtures ready`, puis 42 lignes `OK` et `ALL OK` ; `GET /orvexorm/api/connection` : 200 avec le jeton, 403 sans |
| `orvexj12` | 6/6 (4/6 sans `set orvex_slow_query_ms 200`) |
| `orvexj13` | 12/12 (la requête lente demande `set orvex_slow_query_ms 200`) ; la ligne « slow query » porte `resource`, `dbMs`, `poolWaitMs` et `bridgeMs`, jamais la valeur du paramètre |
| `orvexorm debug add orvex-j13-consumer`, puis `orvexj13 debug on` ; `orvexorm debug clear`, puis `orvexj13 debug off` | 1/1 chaque fois |
| `orvexorm status` | première ligne `..., game gta5` ou `game rdr3`, puis le temps base par ressource |
| `orvexstudio`, puis `GET /orvexorm/api/queries` | entrées de `orvex-j13-consumer` avec le jeton, SQL coupé à 300 caractères, aucune valeur de paramètre ; 403 sans jeton |
| `profiler record 200`, `orvexj13`, `profiler saveJSON <fichier>` | le fichier contient les scopes `orvexorm:sql`, `orvexorm:hydrate` et `orvexorm:cache` |
| `orvexj13spoof`, puis `orvexj13 shutdown spoofed` | 1/1 : le rappel `ORM.onShutdown` ne tourne pas. `orvexj13 shutdown`, sans `spoofed`, demande un vrai txAdmin : FXServer réserve le nom `monitor` à txAdmin, on ne peut pas le simuler |
| `set orvex_large_result_rows 2000`, puis `orvexbig 2001` | avertissement « received 2001 rows … (orvex_large_result_rows: 2000) » |
| `orvexaudit` | 8 lignes `OK`, aucune `ECHEC` |
| `orvexbig 1000 5000 10000 10001` | trois lectures, puis `RESULT_TOO_LARGE` pour 10 001 lignes |
| 20 × `restart orvexorm`, puis `orvexj9 conns` | autant de connexions qu'au départ, aucune fuite |
| `quit` | connexions retombées à 0 côté base (l'erreur de segmentation de l'artefact au `quit` est connue) |

### 13.4 Distant et TLS

Joindre une base par une adresse non locale (le conteneur `mysql84` par son adresse sur le bridge Docker, ou un vrai serveur) avec un utilisateur `REQUIRE SSL` :

| Chaîne | Attendu |
|---|---|
| `…?sslrootcert=certs/ca.pem` (CA copiée dans `orvexorm/certs/`) | connexion, `tls=true` |
| `…?sslmode=disable` | `TLS_REQUIRED` au chargement |
| sans CA | `TLS_CERT_INVALID`, nouvelle tentative différée |
| serveur sans TLS (`mariadb114-notls`, port 33115) | `TLS_UNAVAILABLE` |

Un vrai nom DNS, porté par le certificat, reste à vérifier : la recette rc.1 n'a pu passer que par une adresse IP (pas de droit d'écrire dans `/etc/hosts`).

