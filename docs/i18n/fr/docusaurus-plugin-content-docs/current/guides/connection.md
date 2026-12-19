---
sidebar_position: 1
title: "Connexion à la base, TLS et convars — ORM Lua FiveM"
sidebar_label: "Connexion et TLS"
description: "Configure la connexion d'OrvexORM 2.0 à MySQL, MariaDB ou PostgreSQL : chaîne de connexion, TLS local et distant, certificat auto-signé, pool, délais, socket, XAMPP et convars."
---

# Connexion et TLS

OrvexORM 2.0 se connecte lui-même à la base, avec son propre pilote : il n'a besoin d'aucune autre ressource de base de données ([Migrer vers la 2.0](/docs/migration-2.0) détaille le passage depuis la 1.x). Tout se règle dans le `server.cfg`, par une chaîne de connexion et quelques convars.

## La chaîne de connexion

Le pilote lit la convar `orvex_connection_string`. Si elle est vide, il lit `mysql_connection_string`, celle que la plupart des serveurs FiveM ont déjà pour oxmysql ou mysql-async : un serveur qui l'a déjà garde donc sa configuration. {/* legacy-driver: compat 1.x */}

```cfg title="server.cfg"
set orvex_connection_string "mysql://fivem:motdepasse@127.0.0.1/fivem"
```

Le début de l'URL choisit la base :

| Début de l'URL | Base | Port par défaut |
|---|---|---|
| `mysql://` | MySQL 8.0 ou plus, ou MariaDB 10.4 ou plus | 3306 |
| `mariadb://` | MariaDB 10.4 ou plus (même dialecte que `mysql://`) | 3306 |
| `postgres://` ou `postgresql://` | PostgreSQL 14 ou plus | 5432 |

Le pilote lit le vrai moteur à la connexion : un `mysql://` qui pointe sur MariaDB (XAMPP, par exemple) fonctionne sans autre réglage. `OrvexORM.dialect()` renvoie `"mysql"` ou `"postgres"` d'après la chaîne, sans toucher la base.

Si les deux convars sont vides, chaque appel échoue avec `CONFIG_MISSING`. Une chaîne mal écrite donne `CONFIG_INVALID`, avec la position et le nom de la clé en cause, jamais sa valeur.

:::danger[`set`, jamais `setr` ni `sets`]
Écris toujours `set orvex_connection_string ...`. `setr` envoie la valeur à **tous les joueurs** connectés, et `sets` la publie dans la liste des serveurs : ton mot de passe serait public. La même règle vaut pour `orvex_studio_token`.
:::

### Forme URL

```
schéma://utilisateur:motdepasse@hôte:port/base?option=valeur&option=valeur
```

- Le mot de passe est décodé en encodage pourcent : un `%` s'écrit `%25`, un `@` `%40`, un `/` `%2F`, un `?` `%3F` (les options commencent au premier `?` : un `?` non encodé coupe le mot de passe). Quand un `@` suit le premier `?`, le refus de la chaîne se termine par cette piste, et une option inconnue qui contient un `@` déclenche un avertissement ; voir [Dépannage](./troubleshooting.md#la-chaîne-de-connexion-est-refusée). Un mot de passe qui contient à la fois `@` et `/` non encodés est refusé comme ambigu.
- Un utilisateur sans mot de passe s'écrit `mysql://root@localhost/fivem`.
- Une adresse IPv6 se met entre crochets : `postgres://app:pw@[::1]/game`.
- Un socket local passe par `socketPath` ou par `host` suivi d'un chemin absolu :

```cfg
set orvex_connection_string "mysql://fivem:pw@localhost/fivem?socketPath=/var/run/mysqld/mysqld.sock"
set orvex_connection_string "postgres://fivem:pw@/fivem?host=/var/run/postgresql"
```

Un socket ne passe jamais par TLS : il doit rester local. Sous Windows, un chemin qui commence par deux barres (`//serveur/pipe/MySQL`) vise une autre machine et il est refusé ; le canal nommé local s'écrit `//./pipe/MySQL`, avec un seul nom après `//./pipe/` : sans `/`, sans `\`, ni `.` ou `..`, même encodés en `%`. Sinon, Windows pourrait réécrire `//./pipe/../UNC/serveur/...` vers une autre machine.

### Forme clé=valeur

La forme clé=valeur habituelle des serveurs FiveM reste acceptée, avec ses alias (`server`, `ip`, `hostname`, `uid`, `user id`, `pwd`, `pass`, `db`, `dbname`, `initial catalog`, `socket`...). Elle désigne toujours MySQL ou MariaDB :

```cfg
set mysql_connection_string "user=fivem;password=motdepasse;host=127.0.0.1;port=3306;database=fivem"
```

Dans cette forme, le mot de passe est pris tel quel, espaces compris, comme dans les chaînes FiveM existantes, sauf les espaces finaux quand le mot de passe est la dernière clé : termine alors la chaîne par `;` pour les garder. Les autres valeurs perdent leurs espaces.

### Options

Les options se placent après `?` dans une URL, ou comme des clés de plus dans la forme clé=valeur.

| Option | Défaut | Rôle |
|---|---|---|
| `sslmode` (alias `ssl-mode`, `ssl_mode`, `ssl`) | selon l'hôte | Politique TLS, voir [TLS](#tls) |
| `sslrootcert` | aucun | Certificat de l'autorité qui a signé celui du serveur, chemin relatif à la ressource `orvexorm`, ou `system` (les autorités reconnues par défaut par Node, voir [Les modes](#les-modes)) |
| `poolSize` (alias `connectionLimit`) | 10 | Connexions ouvertes au plus (1 à 100). Les transactions interactives en reçoivent `poolSize - 2` au plus : en dessous de 3, `ORM.interactive` n'a plus aucune connexion et le pilote le signale par un avertissement au démarrage |
| `connectTimeout` (ms) ou `connect_timeout` (s) | 10 000 ms | Délai d'ouverture d'une connexion |
| `acquireTimeout` (ms) | 10 000 | Attente d'une connexion libre du pool, au-delà `POOL_TIMEOUT` |
| `maxWaiting` | 1 000 | Requêtes en attente d'une connexion, au-delà `POOL_BUSY` |
| `maxRows` | 10 000 | Lignes d'un résultat, au-delà `RESULT_TOO_LARGE` (1 à 10 000 000) |
| `maxResultBytes` | 128 Mio | Taille d'un résultat (1 Mio à 1 Gio). Une ligne seule est aussi limitée à 64 Mio : au-delà, la connexion est fermée en `PROTOCOL_ERROR` |
| `timezone` | `local` | Fuseau des dates sans fuseau : `local`, `utc` ou un décalage comme `+02:00`. Avec `utc` ou un décalage, le pilote règle aussi le fuseau de la session (`SET time_zone` sur MySQL et MariaDB, `TimeZone` sur PostgreSQL). MariaDB accepte un décalage de `-12:59` à `+13:00`, MySQL de `-13:59` à `+14:00` ; au-delà, l'ouverture échoue en `CONFIG_INVALID`. Garde `local` avec les modèles, qui relisent les dates dans ce fuseau |
| `allowCleartextPassword` | `false` | Mot de passe en clair, seulement sur un TLS vérifié |

Les options des anciens connecteurs MySQL qui n'ont pas d'effet ici (`multipleStatements`, `charset`, `namedPlaceholders`, `supportBigNumbers`, `dateStrings`, `waitForConnections`...) sont ignorées avec un avertissement au démarrage. `charset=utf8mb4`, que les recettes txAdmin ajoutent, est accepté sans avertissement, puisque le pilote utilise toujours utf8mb4. Une option inconnue l'est aussi, sans que son texte soit recopié dans le journal.

:::caution[Mémoire]
`maxResultBytes` vaut pour chaque résultat. Dans le pire cas, le pilote garde en mémoire `poolSize × maxResultBytes`. Sur une machine juste en mémoire, baisse l'une des deux valeurs.
:::

:::caution[Fuseau de session et fonctions du serveur]
Avec `timezone=utc` ou un décalage, le fuseau de la session vaut aussi pour `NOW()`, `CURRENT_TIMESTAMP`, `CURDATE()` et les colonnes `DATETIME` en `DEFAULT CURRENT_TIMESTAMP` : sur un serveur MySQL ou MariaDB qui n'est pas en UTC, elles donnent l'heure UTC (ou celle du décalage), et non plus l'heure locale du serveur. Les lignes `DATETIME` écrites avant ce réglage restent en heure locale : une même colonne peut alors mêler deux fuseaux. Si tu passes à `timezone=utc` sur un tel serveur, vérifie ces colonnes, ou garde `local`.
:::

:::caution[Gros résultats et saccades]
Un résultat arrive en Lua d'un seul bloc, sur le thread principal du serveur. Sur FXServer, 50 000 lignes étroites ont coûté 290 ms et 34 Mo de plus (mesure du spike S1) : tous les joueurs le ressentent. C'est pourquoi `maxRows` vaut 10 000 par défaut. Pagine les lectures avec `limit` et `offset` (ou `paginate`) au lieu de tout lire d'un coup. Au-delà de `orvex_large_result_rows` lignes (10 000 par défaut) dans un résultat ou un lot, le pilote écrit un avertissement qui nomme la ressource et le nombre de lignes, jamais le SQL, au plus une fois par minute et par ressource. Chaque gros résultat est compté dans `stats().largeResults`, même quand l'avertissement n'est pas répété. Avec la valeur par défaut, une requête seule ne l'atteint que si tu relèves `maxRows` ; baisse-la (`set orvex_large_result_rows 1000`) pour repérer les ressources qui lisent trop avant qu'elles ne tombent sur `RESULT_TOO_LARGE`.
:::

## TLS

### La règle

| Hôte | Chiffrement par défaut | Sans TLS |
|---|---|---|
| `localhost`, `127.0.0.1`, `::1`, socket local | aucun | accepté |
| Tout autre hôte | TLS avec vérification complète du certificat (`verify-full`) | refusé |

Tout le reste est un hôte **distant** : une IP du réseau local, `10.x`, `192.168.x`, le nom d'un service Docker, mais aussi `localhost.` (avec un point final), `127.1` ou `0.0.0.0`. Le pilote ne fait aucune résolution DNS pour décider. Pour `localhost`, il vérifie après la connexion que l'adresse jointe est bien une adresse de boucle locale, avant d'envoyer le moindre identifiant.

Vers un hôte distant, il n'y a jamais de repli en clair :

- si le serveur ne sait pas chiffrer, la connexion échoue en `TLS_UNAVAILABLE` ;
- si la chaîne demande le clair (`sslmode=disable`, `allow` ou `prefer`), elle échoue en `TLS_REQUIRED` ;
- si le certificat ne se vérifie pas, elle échoue en `TLS_CERT_INVALID`.

TLS 1.2 au minimum. En local, TLS reste possible si tu le demandes avec un `sslmode`, sauf sur un socket local : il n'est jamais chiffré, donc le pilote ignore le `sslmode` et l'écrit en avertissement dans le journal.

### Les modes

| `sslmode` | Chiffré | Certificat vérifié | Nom d'hôte vérifié |
|---|---|---|---|
| `verify-full` (défaut en distant ; alias `verify-identity`, `ssl=true`) | Oui | Oui | Oui |
| `verify-ca` (avec `sslrootcert`) | Oui | Oui | Non |
| `require` (alias `required`, `ssl={"rejectUnauthorized":false}`) | Oui | Non | Non |
| `disable`, `allow`, `prefer` | Non | — | — |

Comme avec libpq : `verify-ca` exige un fichier `sslrootcert`, et `sslrootcert=system` n'est accepté qu'avec `verify-full`. `system` désigne les autorités publiques que Node reconnaît par défaut (la liste Mozilla embarquée dans Node, plus le fichier `NODE_EXTRA_CA_CERTS`), et non le magasin de certificats du système d'exploitation : une autorité installée seulement dans ce magasin, comme celle d'une entreprise, est refusée ; indique alors son fichier dans `sslrootcert`. `require` avec un fichier `sslrootcert` vaut `verify-ca`.

### Certificat auto-signé : `verify-ca`

Une base hébergée sur une autre machine a souvent un certificat auto-signé. Copie le certificat de l'autorité qui l'a signé dans la ressource `orvexorm` (par exemple `orvexorm/certs/ca.pem`) et indique-le :

```cfg
set orvex_connection_string "mysql://fivem:pw@10.0.0.5/fivem?sslmode=verify-ca&sslrootcert=certs/ca.pem"
```

Le chemin est relatif au dossier de la ressource `orvexorm` ; un chemin absolu ou qui contient `..` est refusé.

`sslmode=require` chiffre sans vérifier : un serveur intercalé pourrait lire le trafic et faire baisser l'authentification (md5, voire aucune sur PostgreSQL). Le pilote l'écrit en avertissement dans le journal. Préfère `verify-ca`.

:::caution[MySQL 8, `caching_sha2_password` et `require`]
Le pilote n'envoie jamais le mot de passe sur un TLS non vérifié. Or MySQL 8 demande ce mot de passe à la première connexion d'un utilisateur `caching_sha2_password` (le défaut de MySQL 8) après chaque redémarrage du serveur ou `FLUSH PRIVILEGES`. Avec `sslmode=require` vers un hôte distant, la connexion échoue alors en `AUTH_UNSUPPORTED` jusqu'à ce qu'un autre client remplisse ce cache. Ce refus dépend de l'état du serveur : le pool réessaie avec un délai qui double, 2 min au plus et repart seul dès que le cache est rempli. La correction durable : `sslmode=verify-ca` avec `sslrootcert`.
:::

### Activer TLS sur le serveur

- **MySQL 8** génère au premier démarrage un certificat auto-signé et son autorité (`ca.pem`, dans le dossier de données). Copie ce `ca.pem` dans la ressource et utilise `sslmode=verify-ca`.
- **MariaDB** : renseigne `ssl_cert`, `ssl_key` et `ssl_ca` dans la section `[mariadb]` de la configuration, puis redémarre. Sans certificat configuré, MariaDB 11.4 et plus en génère un à chaque démarrage, qu'aucun `sslrootcert` ne peut vérifier : seul `require` l'accepte.
- **PostgreSQL** : `ssl = on`, `ssl_cert_file` et `ssl_key_file` dans `postgresql.conf`, et des lignes `hostssl` dans `pg_hba.conf`.

### Docker et réseau local

Une base dans un autre conteneur, sur le réseau local ou derrière une IP privée est distante : sans TLS, elle est refusée. Deux solutions :

- active TLS sur la base, comme ci-dessus ;
- si FXServer tourne sur la même machine que le conteneur, publie le port de la base sur la boucle locale (`127.0.0.1:3306:3306`) et connecte-toi à `127.0.0.1`.

## Authentification

| Base | Méthodes acceptées |
|---|---|
| MySQL | `caching_sha2_password`, `mysql_native_password` |
| MariaDB | `mysql_native_password` |
| PostgreSQL | SCRAM-SHA-256, md5, `trust` ; mot de passe en clair seulement avec `allowCleartextPassword=true` sur un TLS vérifié |

Une autre méthode (`client_ed25519`, `sha256_password`, Kerberos, GSS, SSPI, SCRAM-PLUS...) donne `AUTH_UNSUPPORTED`, avec l'instruction `ALTER USER` qui convient à ton serveur. Un mot de passe refusé donne `AUTH_FAILED`.

Les serveurs plus anciens que MySQL 8.0, MariaDB 10.4 ou PostgreSQL 14 sont refusés à la connexion avec `CONNECT_FAILED`. MySQL et MariaDB sont vérifiés avant tout envoi d'identifiant. PostgreSQL ne donne sa version qu'après la connexion : il est vérifié juste après.

## Pool et démarrage

Le pool appartient à la ressource `orvexorm` et sert toutes les ressources qui importent l'ORM. Il ouvre ses connexions une par une, à la demande, jusqu'à `poolSize`. Une connexion inactive depuis 30 s est vérifiée par un ping avant de resservir ; une connexion inutilisée depuis 10 min est fermée.

- **Démarrage** : tant que la base n'a jamais répondu, les requêtes attendent jusqu'à `orvex_boot_wait_ms` (60 s par défaut). La base peut donc démarrer après `orvexorm`.
- **Panne** : après trois échecs de connexion d'affilée, le pool n'ouvre plus de connexion jusqu'à la tentative suivante, et une requête sans connexion disponible échoue tout de suite en `CONNECT_FAILED`. Un mot de passe refusé ou un problème TLS espace les tentatives de 5 min et n'est journalisé qu'une fois. Seule exception : le refus `caching_sha2_password` décrit dans [TLS](#tls), qui garde le délai court.
- **Reprise** : après un redémarrage de la base, les requêtes en cours échouent en `CONNECTION_LOST`, puis le pool rouvre ses connexions sans redémarrer la ressource. Le pilote ne rejoue jamais une requête de lui-même.
- **Arrêt** : `stop orvexorm` ferme toutes les connexions sur-le-champ ; la base annule les transactions qui n'étaient pas validées.

Attends la base avant tes migrations avec `OrvexORM.ready()` :

```lua
CreateThread(function()
    local info = OrvexORM.ready()   -- lève une erreur typée si la base reste injoignable
    print(("Base %s %s, TLS : %s"):format(info.flavor, info.serverVersion, tostring(info.tls)))
    OrvexORM.migrate()
end)
```

Si une autre ressource de base de données reste démarrée pour un framework (ESX, QBCore, Qbox), les deux pools coexistent : vérifie que `max_connections` de la base couvre les deux.

### Dimensionner le pool

Un FXServer ouvre au plus `poolSize` connexions, plus une connexion annexe sur MySQL et MariaDB, qui sert au `KILL QUERY` et ne s'ouvre qu'après le dépassement de délai d'une requête. Sur PostgreSQL, une demande d'annulation n'occupe pas de place côté serveur.

Pour dimensionner la base, additionne :

- `poolSize + 1` pour chaque FXServer (ou instance) qui fait tourner OrvexORM ;
- tous les autres pools branchés sur la même base : une autre ressource de base de données gardée pour un framework, Studio, outils d'administration ;
- une marge : MySQL garde une place de plus pour les utilisateurs `SUPER`, et PostgreSQL réserve `superuser_reserved_connections` (3 par défaut).

Le total doit rester sous le `max_connections` de la base. N'augmente `poolSize` que si `orvexorm status` montre un `waiting` durablement supérieur à 0, ou si des erreurs `POOL_TIMEOUT` apparaissent, pas avant.

Quand des appels ne trouvent pas de connexion libre (`POOL_TIMEOUT`, `POOL_BUSY`), la console le signale au plus une fois par minute, avec le nombre d'appels refusés depuis le dernier message et le `poolSize` en cours. Cherche d'abord les requêtes lentes ou les transactions longues : un pool plus grand ne fait que les masquer.

## Les convars

| Convar | Défaut | Rôle |
|---|---|---|
| `orvex_connection_string` | — (repli `mysql_connection_string`) | Chaîne de connexion |
| `orvex_query_timeout` | 60 000 | Délai maximal d'une requête, en ms. `0` le désactive (déconseillé) |
| `orvex_transaction_timeout` | 30 000 | Délai maximal d'une [transaction interactive](/docs/guides/transactions#transactions-interactives), en ms (1 000 à 300 000) |
| `orvex_transaction_isolation_level` | `READ COMMITTED` (repli `mysql_transaction_isolation_level`) | Niveau d'isolation : un nom, ou `1` à `4` |
| `orvex_boot_wait_ms` | 60 000 | Attente de la première connexion au démarrage, en ms (0 à 600 000) |
| `orvex_slow_query_ms` | 0 (désactivé) | Seuil du journal des requêtes lentes, en ms |
| `orvex_large_result_rows` | 10 000 | Nombre de lignes d'un résultat ou d'un lot au-delà duquel le pilote avertit (0 à 10 000 000). `0` coupe l'avertissement et `stats().largeResults` |
| `orvex_debug` | vide (chaque ressource suit son `ORM.debug()`) | Mode debug piloté depuis le serveur : `true` (ou `1`) dans toutes les ressources, `false` (ou `0`) nulle part, ou une liste de ressources séparées par des virgules. Renseignée, elle passe avant [`ORM.debug()`](/docs/api/orm#ormdebugenabled) |
| `orvex_error_events` | `true` | `false` (ou `0`) coupe l'[événement `orvexorm:error`](/docs/guides/errors#événement-derreur) |
| `orvex_studio_token`, `orvex_studio_allow`, `orvex_studio_host` | — | Réglages du [Studio](/docs/guides/studio) |

Le pilote lit ses convars au démarrage de la ressource `orvexorm` : après un changement, fais `restart orvexorm`. Seules `orvex_slow_query_ms`, `orvex_debug` et `orvex_error_events`, lues par l'ORM, s'appliquent dans la seconde.

Dans FxDK, la page **Project Settings** regroupe les principales convars sous **OrvexORM** : la chaîne de connexion (masquée, jamais pré-remplie), `orvex_query_timeout`, `orvex_transaction_timeout`, `orvex_boot_wait_ms`, `orvex_slow_query_ms`, `orvex_large_result_rows` et `orvex_error_events`, avec leurs valeurs par défaut et leurs bornes. Elles restent de simples convars `set` : aucune n'est envoyée aux joueurs ni publiée dans la liste des serveurs. Sur un serveur sans FxDK, rien ne change : tu les règles dans le `server.cfg` comme avant.

`orvex_debug` désigne les ressources exactement comme `GetCurrentResourceName()` les renvoie, casse comprise. Les lignes de debug contiennent le SQL et le nombre de paramètres, jamais leurs valeurs.

`orvex_transaction_isolation_level` est strict : une valeur inconnue empêche le démarrage (`CONFIG_INVALID`). `mysql_transaction_isolation_level` reste tolérante : une valeur hors de 1 à 4 retombe sur `READ COMMITTED` avec un avertissement.

Ces convars `mysql_*` n'ont aucun effet sur OrvexORM : `mysql_slow_query_warning`, `mysql_debug`, `mysql_ui`, `mysql_log_size`.

## Délais et annulation

À l'échéance d'`orvex_query_timeout`, l'appel lève `QUERY_TIMEOUT` (`query timed out after N ms: <début de la requête>`) et le pilote annule la requête sur le serveur (`KILL QUERY` sur MySQL et MariaDB, `CancelRequest` sur PostgreSQL). Une écriture expirée a pu s'appliquer malgré l'erreur : vérifie avant de recommencer.

Un appel peut seulement **raccourcir** ce délai, jamais l'allonger : `tx:query(sql, params, { timeoutMs = 2000 })`.

## Journal des requêtes lentes

```cfg
set orvex_slow_query_ms 200
```

Toute requête qui dure au moins 200 ms est écrite en avertissement, avec les 80 premiers caractères du SQL (espaces regroupés), sa durée et le seuil, jamais ses paramètres. Les modèles, le SQL brut, les transactions et les transactions interactives sont couverts. Une requête en échec est journalisée aussi.

La ligne nomme aussi la ressource qui a envoyé la requête (`resource`) et, quand le pilote le sait, découpe `durationMs` en trois :

```json
{"bridgeMs":20.5,"dbMs":41.5,"durationMs":312,"level":"warn","message":"[OrvexORM] slow query","poolWaitMs":250,"resource":"my_shop","service":"orvexorm","sql":"SELECT * FROM `shops` WHERE `id` = ?","thresholdMs":200,"timestamp":"2026-12-18T20:14:03Z"}
```

- `dbMs` : le temps passé sur la connexion, mesuré par le pilote. Ce n'est pas un temps « pur base » : un pilote surchargé le gonfle aussi.
- `poolWaitMs` : l'attente d'une connexion libre. Une valeur haute veut dire que le pool est plein : regarde [Surveiller le pilote](#surveiller-le-pilote).
- `bridgeMs` : le reste, entre la ressource et le pilote (exports, ticks du serveur). Une valeur haute désigne un serveur qui gèle, pas la base.

Le seuil porte sur `durationMs`, tout le temps qu'a attendu la ressource : un serveur gelé apparaît donc lui aussi. Pour une transaction, `dbMs` additionne ses requêtes. Les transactions interactives, et les pilotes perso qui ne donnent pas ces temps, n'affichent que `resource` et `durationMs`.

Les valeurs passées en paramètres n'apparaissent jamais. En revanche, un littéral écrit directement dans du SQL brut apparaît dans l'extrait, sauf les mots de passe des formes `IDENTIFIED BY '…'`, `PASSWORD('…')` et `PASSWORD '…'`, qui sont masqués.

## Surveiller le pilote

La ressource `orvexorm` expose deux exports de lecture. Comme tous ses exports, ils répondent par une enveloppe `{ ok = true, value = ... }` ou `{ ok = false, error = ... }` :

```lua
local info = exports.orvexorm:info().value
-- version, dialect ("mysql" ou "postgres"), flavor ("mysql", "mariadb", "postgres"),
-- serverVersion, ready, tls, limits, game ("gta5" ou "rdr3") ; jamais l'hôte ni les identifiants

local stats = exports.orvexorm:stats().value
```

Depuis une ressource qui importe l'ORM, [`OrvexORM.stats()`](/docs/api/orm#ormstats) renvoie la même table sans l'enveloppe, et [`OrvexORM.ping()`](/docs/api/orm#ormping) mesure un aller-retour avec la base (dans un thread).

`stats()` donne :

- `pool` : `size`, `open`, `idle`, `busy`, `waiting`, état du disjoncteur (`breaker`, `consecutiveFailures`) ;
- `sessions` : transactions interactives ouvertes (`open`, `pinned`, `waiting`, `byResource`) ;
- `counters`, `errors` (nombre d'erreurs par code), `resources` (appels par ressource) ;
- `largeResults` : nombre de résultats (ou de lots) de plus de `orvex_large_result_rows` lignes (10 000 par défaut), par ressource ; le total est dans `counters.largeResults` ;
- `latency` : pour `queries` (transactions interactives comprises), `batches`, `pings` et `sessions` (l'ouverture d'une transaction interactive), attente du pool comprise :
  - `count`, `totalMs` et `maxMs` (l'appel le plus lent) depuis le démarrage ;
  - `peakMs` : l'appel le plus lent depuis le démarrage ou le dernier `orvexorm reset` ;
  - `recent` : sur la dernière minute (`windowMs`, au plus les 4 096 derniers appels), `count`, `p50Ms`, `p95Ms`, `p99Ms` et `maxMs`.

  `commit` et `rollback` ne sont pas mesurés ;
- `resourceLatency` : le temps passé sur la base par chaque ressource depuis le démarrage, son dernier arrêt ou le dernier `orvexorm reset`. Il compte ses requêtes, ses lots et l'ouverture de ses transactions interactives, attente du pool comprise : `count`, `totalMs`, `maxMs` et `recentP95Ms` (p95 de ses appels de la dernière minute, au plus ses 256 derniers). Une ressource qui s'arrête perd cette entrée, pas son compte dans `resources` ; ses appels encore en cours à l'arrêt ne sont pas mesurés, même après son redémarrage. 256 ressources au plus sont mesurées à la fois ; les appels des autres restent comptés dans `resources` ;
- `statements` : succès (`hits`) et échecs (`misses`) du cache des requêtes préparées, sur MySQL et MariaDB ; `nil` sur PostgreSQL ;
- `bridge.droppedAnswers` : réponses non envoyées à une ressource arrêtée entre-temps.

Ni le SQL ni les paramètres n'y figurent.

### La commande console `orvexorm`

Depuis la console du serveur (txAdmin compris), `orvexorm status` affiche `info()` et `stats()` en quelques lignes : version, base, jeu (`gta5` ou `rdr3`), état du pool, compteurs, erreurs par code, gros résultats par ressource, percentiles de la dernière minute et les 10 ressources qui passent le plus de temps sur la base (appels, total, max, p95 de la dernière minute). Rien sur l'hôte, l'utilisateur, le mot de passe ou la base, ni SQL ni paramètre. `orvexorm reset` remet à zéro les `peakMs`, la fenêtre récente et le temps par ressource, pour mesurer après un pic. La commande est restreinte, et un joueur qui la tape ne reçoit rien. Une autre ressource du serveur peut en revanche la lancer par `ExecuteCommand`, que le pilote ne distingue pas de la console : la ligne écrite par `orvexorm reset` nomme donc la ressource qui l'a lancée (ou indique la console), pour qu'une remise à zéro inattendue se voie dans le journal.

`orvexorm debug` affiche la valeur actuelle de `orvex_debug`. `orvexorm debug add <ressource>` active le mode debug pour une ressource de plus, `orvexorm debug remove <ressource>` la retire de la liste, et `orvexorm debug clear` vide la convar : chaque ressource suit de nouveau son `ORM.debug()`. Retirer la dernière ressource de la liste a le même effet. Quand la convar vaut `true`, `add` et `remove` ne changent rien : fais d'abord `clear`. Comme pour `reset`, chaque changement écrit une ligne qui nomme la ressource à l'origine du changement, ou la console.

## Exploitation et incident

Pendant un incident, tape d'abord `orvexorm status` dans la console, puis suis la ligne qui correspond au symptôme.

### Toutes les requêtes échouent

- `ready false` et `breaker` ouvert, avec `errors` en `CONNECT_FAILED` ou `CONNECT_TIMEOUT` : la base est injoignable. Vérifie qu'elle tourne et que le pare-feu laisse passer. Le pool repart seul quand elle revient.
- `CONFIG_INVALID` qui cite l'option `timezone` : le serveur refuse ce décalage (plage dans le message). Choisis un décalage accepté ou `local`, puis `restart orvexorm`.
- `AUTH_FAILED` ou `TLS_*` : le mot de passe ou TLS est à corriger. Le pool attend 5 min entre deux tentatives : après la correction, `restart orvexorm` évite d'attendre.
- `AUTH_UNSUPPORTED` juste après un redémarrage de MySQL, avec `sslmode=require` : voir [TLS](#tls). La reprise est automatique en 2 min au plus après la prochaine connexion d'un autre client. Chaque tentative refusée coupe la connexion en pleine authentification, et un MySQL dont le cache d'hôtes est actif peut la compter dans `max_connect_errors` (100 par défaut) : si le cache reste vide plusieurs heures, l'hôte de FXServer finit bloqué, même après la reprise, jusqu'à un `FLUSH HOSTS` (ou `TRUNCATE performance_schema.host_cache`). La vraie correction reste `sslmode=verify-ca` ou `verify-full`.

### Les requêtes attendent

- `waiting` élevé dans `pool`, avec des `POOL_TIMEOUT` ou `POOL_BUSY` : toutes les connexions sont prises. Cherche la ressource qui en garde le plus dans `calls by resource` et dans `sessions` (`byResource`), puis ses requêtes lentes dans le [journal](#journal-des-requêtes-lentes).
- `p95Ms` ou `p99Ms` de `queries` en hausse sans attente du pool : la base elle-même ralentit (verrous, index manquant).
- Pour trouver la ressource en cause : celle en tête de `database time by resource` est celle qui occupe le plus la base. Un gros total avec un p95 bas, ce sont beaucoup d'appels courts (une boucle, un cache absent) ; un p95 élevé, ce sont des requêtes lentes, à retrouver dans le [journal](#journal-des-requêtes-lentes).

### Le serveur saccade

- `largeResults` qui augmente pour une ressource : elle lit trop de lignes d'un coup. Pagine ses lectures (voir « Gros résultats et saccades » plus haut).
- Mémoire Lua qui grossit avec le cache actif : `OrvexORM.cacheStats()` donne `bytes` et `maxBytes` (voir le [guide du cache](./cache.md)).

Après la correction, `orvexorm reset` puis un nouveau `orvexorm status` quelques minutes plus tard montrent si les percentiles sont revenus à la normale.

### Profiler l'ORM

Pour savoir quelle part d'une frame revient à l'ORM lui-même, enregistre un profil avec le profiler de FXServer : `profiler record 500` dans la console du serveur, puis `profiler view`, qui affiche un lien à ouvrir dans Chrome (voir la [doc FiveM sur le profiler](https://docs.fivem.net/docs/scripting-manual/debugging/using-profiler/)). Pendant l'enregistrement, le travail Lua d'OrvexORM apparaît dans la ressource qui l'importe, sous trois scopes :

| Scope | Ce qu'il couvre |
|---|---|
| `orvexorm:sql` | La construction du SQL : query builder et requêtes des modèles |
| `orvexorm:hydrate` | Le passage des lignes aux instances : décodage des colonnes `json` et des dates, copie des lignes du cache |
| `orvexorm:cache` | Les clés du cache, le stockage d'un résultat, l'invalidation d'une table |

L'attente de la base n'entre pas dans ces scopes : aucun ne reste ouvert pendant un appel à la base, et aucun n'entoure tes hooks. Côté base, regarde le [journal des requêtes lentes](#journal-des-requêtes-lentes) et `orvexorm status`.

Rien à activer. L'ORM regarde au plus une fois par seconde si le profiler enregistre : les scopes apparaissent donc moins d'une seconde après `profiler record`. Hors enregistrement, un appel couvert ne coûte qu'une lecture de l'horloge.

## Arrêt du serveur avec txAdmin

Quand txAdmin arrête ou redémarre le serveur, il prévient d'abord les ressources, puis tue le processus. Ce qu'une ressource n'a pas écrit à ce moment-là est perdu. Après, rien n'est garanti : txAdmin lui-même déconseille de compter sur ces événements quand la cohérence des données est critique. Une sauvegarde importante s'écrit donc aussi en cours de partie, pas seulement à la fin.

### Sauvegarder sur les annonces de redémarrage

Avant un redémarrage planifié, txAdmin envoie plusieurs fois `txAdmin:events:scheduledRestart`, avec `secondsRemaining`. C'est le bon moment pour sauvegarder : il reste du temps, et un échec peut encore être rattrapé. Comme tout événement local, n'importe quelle ressource peut l'envoyer : vérifie qu'il vient de `monitor`.

```lua
AddEventHandler("txAdmin:events:scheduledRestart", function(event)
    if GetInvokingResource() ~= "monitor" then return end
    if event.secondsRemaining <= 60 then
        CreateThread(savePlayers)
    end
end)
```

### À l'annonce de l'arrêt

Juste avant de tuer le processus, txAdmin envoie `txAdmin:events:serverShuttingDown` avec `delay`, les millisecondes qui restent. [`OrvexORM.onShutdown(fn, opts?)`](/docs/api/orm#ormonshutdownfn-opts) lance alors `fn` dans un thread, avec un budget inférieur au délai, et signale dans le log un callback qui tourne encore au-delà. C'est une dernière chance, pas une stratégie : garde cette sauvegarde courte.

À la même annonce, la ressource `orvexorm` écrit une ligne avec le travail encore en cours, par exemple :

```text
[OrvexORM] txAdmin announced the server shutdown in 5000 ms (connections in use: 3, waiting for a connection: 0, interactive transactions open: 1)
```

À ce moment, le pilote ne refuse rien et ne ferme rien : d'autres ressources sauvegardent justement sur cet événement, et l'ordre dans lequel les ressources le reçoivent n'est pas garanti. Les connexions se ferment quand `orvexorm` s'arrête.

## Frontière de confiance

Toute ressource du serveur peut appeler les exports de `orvexorm` (`query`, `batch`, `begin`...) et donc lire ou écrire la base, comme avec tout connecteur de base FiveM. N'installe que des ressources de confiance. Entre ressources, le pilote isole les transactions interactives (une ressource ne peut pas toucher la session d'une autre) et les quotas de sessions.

## Cas courants

### XAMPP ou MariaDB en local

```cfg
set orvex_connection_string "mysql://root@localhost/fivem"
```

XAMPP fournit MariaDB 10.4 ou plus, accepté tel quel. En local, pas de TLS par défaut.

### Base distante chez un hébergeur

```cfg
set orvex_connection_string "mysql://fivem:pw@db.hebergeur.example/fivem"
```

Si l'hébergeur présente un certificat signé par une autorité publique, `verify-full` (le défaut) suffit. Sinon, demande-lui le certificat de son autorité et passe en `verify-ca`.

### PostgreSQL

```cfg
set orvex_connection_string "postgres://fivem:pw@127.0.0.1:5432/fivem"
```

Les différences entre les bases sont décrites dans [Bases de données](/docs/guides/databases).
