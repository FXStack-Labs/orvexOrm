# OrvexORM 2.0.0 sur FXServer

Recette de la section 13 de [CHECKLIST.md](CHECKLIST.md), jouée le 29 décembre 2026 sur le commit `c88f3f4` (`chore(release): 2.0.0`), avec un essai ciblé pour chacun des 6 correctifs arrivés après la recette du 19 décembre. Tout passe sur les six versions de base. Un incident du premier passage reste inexpliqué (section 5).

## 1. Montage

- Artefact FXServer Linux build 38435, `gamename` gta5, sans joueur ni txAdmin : tout se pilote depuis la console.
- `orvexorm` installé depuis `git archive HEAD`. Empreinte du bundle : `sha256 eafe3e559e6309906156e12e8b8b26ee7e5309ac3f9a3b04bb793af7040a2d8c`.
- Bases de `driver/tests/docker/up.sh` : MySQL 8.0.46 et 8.4.13, MariaDB 10.4.34 et 11.4.14, PostgreSQL 14.25 et 17.12.
- Les douze ressources de la section 13.1, plus une ressource et un proxy TCP jetables, gardés hors du dépôt. Le proxy modifie les réponses de la base pour provoquer les deux erreurs de protocole.
- `set orvex_slow_query_ms 200` et `set orvex_large_result_rows 2000` dans `server.cfg`. Le second se lit au démarrage de la ressource : le changer en console demande un `restart orvexorm`.

## 2. Recette, identique sur les six bases

| Contrôle | Résultat |
|---|---|
| Contrôle J8 « à froid » | OK |
| `orvexj7` / `j8` / `j9` / `j10` / `j12` / `j13` | 16/16, 7/7, 15/15, 10/10, 6/6, 12/12 |
| `orvexj10 hold` puis `orvexj10spoof` | la session survit |
| `orvexj10watch` pendant `stop orvex-j10-consumer` | verrou libéré en 12 à 62 ms |
| `orvexj11` + `studio-check.js` | 42 OK, `ALL OK` |
| `/api/connection` et `/api/queries` avec / sans jeton | 200 / 403, aucune valeur de paramètre |
| `orvexorm debug add` / `clear` | 1/1 chaque fois |
| Faux arrêt txAdmin | rappel non lancé |
| Profiler | les trois scopes présents |
| `orvexbig 2001`, puis `1000 5000 10000 10001` | avertissement, puis trois lectures et un refus |
| `orvexaudit` | 8 OK, 0 échec |
| 20 `restart orvexorm` | 20/20, 2 connexions avant, 1 après ; `orvexj7` 16/16 ensuite |
| `SCRIPT ERROR`, connexions après `quit` | 0, 0 |

## 3. Les 6 correctifs

| Correctif | Essai | Résultat |
|---|---|---|
| Sessions d'une ressource arrêtée par un script (`4b20e02`) | `StopResource`, `ExecuteCommand("stop …")`, `ExecuteCommand("restart …")`, `StopResource` + `StartResource`, chacun avec une session au repos puis une requête en cours, sur les six bases | 48/48, session annulée en 21 à 124 ms |
| Même correctif, côté Lua | `StopResource("orvexorm")` pendant une requête | appel rendu en 51 à 140 ms (`DRIVER_UNRESPONSIVE`), reprise après redémarrage |
| `ORM.ready` (`06749be`) | `1500.5` base coupée ; `math.huge` et `NaN` | `CONNECT_TIMEOUT` en 1,5 s ; refusés avec un message clair |
| Manifeste (`9fcbf92`) | métadonnées lues sur le serveur | nombres et booléen typés, plus de `provide` |
| Studio (`aecfa04`) | bannière et page | port réel du serveur, page servie (200) |
| Clé d'annulation PostgreSQL (`09a0683`) | clé retirée, puis clé trop longue | `QUERY_TIMEOUT` et avertissement « cannot be cancelled », aucune annulation envoyée ; `PROTOCOL_ERROR` |
| Dates binaires MySQL (`0c86514`) | toutes les longueurs valides, puis longueur falsifiée d'une `DATE` et d'un `TIME` | valeurs exactes ; `PROTOCOL_ERROR`, requête suivante correcte |

Témoin : sur la 2.0.0-rc.2, les essais `StopResource` et `restart` échouent, la session est encore ouverte 5 s après.

## 4. Distant et TLS (section 13.4)

| Chaîne | Résultat |
|---|---|
| `sslrootcert=certs/ca.pem`, MySQL 8.4 et PostgreSQL 17, utilisateur TLS obligatoire | connecté, `tls true` |
| `sslmode=disable` | `TLS_REQUIRED` |
| sans CA | `TLS_CERT_INVALID` |
| serveur sans TLS | `TLS_UNAVAILABLE` |

## 5. Incident non expliqué

Au premier passage, avec trois serveurs lancés ensemble, le Studio du serveur MariaDB 10.4 a coupé la connexion HTTP (« connection reset ») dès la première requête, sans erreur dans la console. Il n'est pas revenu : les six passages suivants de la recette, puis huit passages de suite sur la même base et le même port, sont bons. La cause n'est pas connue.

## 6. Pas couvert

- Endurance de 24 h, Windows, txAdmin réel, joueur connecté, RedM (rejoué le 19 décembre, avant ces correctifs).
- TLS par un vrai nom DNS sous FXServer (couvert au niveau du pilote par `bun run test:hostname`).
- Page Project Settings de FxDK.

## 7. Deuxième passage, après la revue du code

Rejoué le 29 décembre 2026 sur le commit `ca44740` (bundle `sha256 ad8889dc3a18b3230edca86ba4e11dd9d322f582ea08484254fb48a7ac775c5e`), avec le même montage. Les contrôles de la section 2 donnent les mêmes résultats sur les six bases, ceux de la section 4 aussi, et le témoin en 2.0.0-rc.2 échoue toujours. Le Studio de MariaDB 10.4 (section 5) n'a pas coupé de connexion.

Essais des correctifs de la revue, sur les six bases :

| Correctif | Résultat |
|---|---|
| Colonne `finished` | posée à la fin de chaque migration |
| Migration commencée et jamais terminée | `migrate()` et `rollback()` refusés, puis repris après correction de la ligne |
| Deux tables qui donnent le même nom d'index | les deux index existent, le doublon est refusé (`UNIQUE_VIOLATION`) |
| `updateOrCreate` sur une ligne en cache, supprimée de la base | ligne recréée |
| `where` avec la colonne écrite dans une autre casse | type refusé |
| `createWith` avec un hook `afterCreate` en échec | parent et lignes imbriquées supprimés |
| `changedRows` sur 128 000 lignes (MySQL et MariaDB) | 127 990, valeur exacte |

`autocommit = 0`, la DDL bloquée par un verrou et le délai d'acquisition sont couverts par les tests du pilote, pas par cette recette : ils demandent de régler ou de figer le serveur de base.

**Un essai raté sur 48.** Sur MariaDB 10.4, un des arrêts par script a trouvé la session déjà fermée. La requête était partie à l'heure, mais FXServer n'a affiché la ligne attendue par le banc que 30 s plus tard, après la limite de durée de la session. La cause de ce retard d'affichage n'est pas connue. Le même arrêt, répété 148 fois sur la même base, passe à chaque fois.
