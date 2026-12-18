# OrvexORM 2.0.0-rc.2 sur un serveur RedM

Recette RC de la section 13 de [CHECKLIST.md](CHECKLIST.md), rejouée le 18 décembre 2026 sur un FXServer en mode RedM (`gamename rdr3`), sur le commit `0b696f1` (`main`), sans modifier le code. Tout passe, sur les trois bases. Aucun joueur n'est connecté : comme pour la recette FiveM, tout se pilote depuis la console du serveur.

## 1. Montage

- Artefact FXServer Linux build 38435, le même que pour la recette FiveM. FiveM et RedM partagent le même programme serveur : seul `set gamename rdr3` change (dans `server.cfg` et en `+set gamename rdr3` sur la ligne de commande).
- `orvexorm` installé depuis `git archive HEAD`. Empreinte du bundle : `sha256 1ab4c678…2ab41ef1` (`dist/orvex-driver.js`).
- Les dix ressources de test de la section 13.1, plus deux ressources jetables, gardées hors du dépôt, pour prouver que le serveur tourne bien en mode RedM :
  - une sonde (`game 'common'`) qui affiche la convar `gamename` ;
  - un témoin déclaré `game 'gta5'` seulement, qui doit être refusé.
- `server.cfg` de la section 13.2 (`set orvex_slow_query_ms 200`, `set orvex_studio_token`, `sv_master1 ""`), sur le port 30130, sans oxmysql.
- Bases : `driver/tests/docker/up.sh mysql84 mariadb104 postgres17`.

Au démarrage, sur chaque base :

```text
[orvex-redm-probe] gamename=rdr3 GetGameName()=fxserver
Warning: Resource orvex-gta5-only does not support the current game (rdr3).
[OrvexORM] v2.0.0-rc.2 loaded — ready to use
```

Le refus du témoin `gta5` confirme que le serveur applique bien les règles de RedM. `orvexorm` déclare `game 'common'` : il se charge sans rien de plus, sans `rdr3_warning` dans le manifeste.

## 2. Résultats par base

| Contrôle | MySQL 8.4.13 | MariaDB 10.4.34 | PostgreSQL 17.12 |
|---|---|---|---|
| Démarrage, contrôle J8 « à froid » | OK | OK | OK |
| `orvexj7` | 16/16 | 16/16 | 16/16 |
| `orvexj8` | 7/7 | 7/7 | 7/7 |
| `orvexj9` | 15/15 | 15/15 | 15/15 |
| `orvexj10` | 10/10 | 10/10 | 10/10 |
| `orvexj10 hold` puis `orvexj10spoof` : la session survit | non joué | OK | OK |
| `orvexj12` | 6/6 | 6/6 | 6/6 |
| `orvexaudit` | 8 OK, 0 échec | 8 OK, 0 échec | 8 OK, 0 échec |
| `orvexbig 1000 5000 10000 10001` | 3 lectures, puis `RESULT_TOO_LARGE` | idem | idem |
| `orvexj11` + `studio-check.js` | 42 OK, `ALL OK` | 42 OK, `ALL OK` | 42 OK, `ALL OK` |
| `GET /orvexorm/api/connection` avec / sans jeton | 200 / 403 | 200 / 403 | 200 / 403 |
| Connexions avant / après 20 `restart orvexorm` | 10 / 1 | 10 / 1 | 10 / 1 |
| `orvexj7` après les 20 redémarrages | 16/16 | 16/16 | 16/16 |
| `loaded — ready to use` affiché | 21 fois | 21 fois | 21 fois |
| `SCRIPT ERROR` | 0 | 0 | 0 |
| Connexions après `quit` | 0 | 0 | 0 |

Notes :

- Les 10 connexions avant les redémarrages viennent du test de charge de `orvexj9` (10 threads). Après les redémarrages, le pool repart à une connexion : aucune fuite.
- Sur MariaDB, la base comptait encore une connexion 15 secondes après `quit`, puis 0 quelques secondes plus tard : le temps que FXServer finisse de s'arrêter.
- Sur MySQL, premier passage du serveur, `orvexbig` mesure un tick de 692 ms pour 5 000 lignes (166 ms pour 1 000). Sur MariaDB et PostgreSQL, le tick le plus long reste vers 52 à 61 ms, soit la durée d'un tick à vide. Cet écart n'a pas été rejoué.
- Les avertissements de la console sont ceux que les scénarios provoquent exprès (rollbacks, requêtes lentes, `FORBIDDEN` sans jeton).

## 3. Pas couvert

- `orvexj10watch` pendant `stop orvex-j10-consumer` (verrou libéré à l'arrêt d'un consommateur).
- Le cas distant et TLS (section 13.4).
- MySQL 8.0, MariaDB 11.4 et PostgreSQL 14.
- Un serveur RedM sous Windows ou derrière txAdmin.
- Un vrai joueur RedM connecté. OrvexORM ne tourne que côté serveur, donc ce cas ne touche pas l'ORM.
