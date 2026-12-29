---
sidebar_position: 3
title: "Codes d'erreur de la base — ORM Lua FiveM"
sidebar_label: "Codes d'erreur"
description: "Les erreurs typées d'OrvexORM 2.0 : format, champs, comment les rattraper en Lua avec pcall, et la liste des codes stables (connexion, TLS, pool, requêtes, transactions, contraintes)."
---

# Codes d'erreur

Depuis la 2.0, une requête qui échoue **lève une erreur** au lieu de renvoyer `nil`. Cette erreur porte un **code stable**, le même sur MySQL, MariaDB et PostgreSQL. Compare toujours le code, jamais le texte du message.

## Forme d'une erreur

L'erreur levée est une table Lua (`OrvexDbError`) :

| Champ | Contenu |
|---|---|
| `code` | Code stable : `UNIQUE_VIOLATION`, `QUERY_TIMEOUT`, `TLS_REQUIRED`... |
| `message` | Message en anglais. Il ne contient jamais de paramètre lié, mais celui d'un `QUERY_TIMEOUT` cite les 80 premiers caractères du SQL : un littéral écrit dans du SQL brut peut y apparaître |
| `retryable` | `true` si recommencer plus tard peut réussir (indicatif : l'ORM ne recommence jamais seul, sauf `OrvexORM.interactive` avec [`opts.retries`](/docs/guides/transactions#options)) |
| `sqlState` | Code SQLSTATE de la base, quand il y en a un |
| `dbCode` | Numéro d'erreur MySQL ou MariaDB |
| `constraint` | Nom de la contrainte en cause, quand la base le donne |
| `index` | Dans un lot, numéro de la requête en échec (à partir de 1). Pour un `PARAMS_INVALID` hors lot, position du paramètre fautif (à partir de 1) |
| `dbMessage` | Texte brut renvoyé par la base |

`tostring(err)` donne `[OrvexORM] CODE: message`, donc un `print(err)` ou une erreur non rattrapée restent lisibles.

:::danger[`dbMessage` peut contenir des données]
Le texte de la base peut recopier les valeurs d'une ligne (« Duplicate entry 'license:abc' »). Ne l'envoie jamais à un joueur. Le journal de l'ORM le retire de tout ce qu'il écrit, et le Studio ne le renvoie jamais au navigateur.

N'envoie pas non plus `err.message` ni `tostring(err)` à un client (par exemple avec `TriggerClientEvent`) : envoie seulement `err.code`.

C'est vrai aussi de l'erreur levée par `createMany` ou `createWith` et de celle que renvoie `ORM.transaction` en quatrième valeur : elles portent le `dbMessage` de la requête qui a échoué. Dans un journal, écris `tostring(err)` ou `err.code`, jamais toute la table (`json.encode(err)`). Le message de `createWith` cite aussi les clés des lignes créées (`table#clé`) : il est fait pour les journaux du serveur, pas pour les joueurs.
:::

## Rattraper une erreur

```lua
local ok, err = pcall(User.create, { identifier = license, money = 500 })
if not ok then
    if OrvexDriver.errorCode(err) == "UNIQUE_VIOLATION" then
        print("Ce joueur existe déjà")
    else
        error(err, 0)  -- relève l'erreur sans la modifier
    end
end
```

`OrvexDriver.errorCode(err)` renvoie le code d'une erreur du pilote, et `nil` pour une autre erreur Lua (une faute de frappe dans ton code, une validation du modèle). `err.code` marche aussi quand tu sais que l'erreur vient du pilote.

Les transactions ne lèvent pas toujours :

- `OrvexORM.transaction` renvoie `false, false, "query N failed: CODE: message"` quand une requête du lot échoue, et lève les autres erreurs (base injoignable, `COMMIT_UNKNOWN`) ;
- `OrvexORM.interactive` renvoie `false` et l'erreur quand rien n'a été écrit, et ne lève que `COMMIT_UNKNOWN`. Voir [Transactions](/docs/guides/transactions#ce-que-renvoie-orvexorminteractivefn-opts).

## Configuration et connexion

| Code | Cause | Que faire |
|---|---|---|
| `CONFIG_MISSING` | Ni `orvex_connection_string` ni `mysql_connection_string` | Ajoute la convar avec `set` |
| `CONFIG_INVALID` | Chaîne ou convar mal écrite (le message donne la position et la clé) | Corrige la valeur, puis `restart orvexorm` |
| `CONNECT_FAILED` | Base injoignable, ou disjoncteur ouvert après plusieurs échecs | Vérifie l'hôte, le port et que la base tourne ; le message nomme l'erreur système (`ECONNREFUSED`...) avec une piste, voir [Dépannage](./troubleshooting.md) |
| `CONNECT_TIMEOUT` | Pas de réponse dans `connectTimeout`, ou `OrvexORM.ready()` a expiré | Vérifie le pare-feu et l'adresse |
| `TLS_REQUIRED` | Hôte distant avec un `sslmode` qui accepte le clair | Active TLS, voir [Connexion](/docs/guides/connection#tls) |
| `TLS_UNAVAILABLE` | Hôte distant, mais le serveur ne sait pas chiffrer | Active TLS sur le serveur |
| `TLS_CERT_INVALID` | Certificat non vérifié (autorité inconnue, nom différent) | `sslmode=verify-ca` avec `sslrootcert` pour un certificat auto-signé |
| `AUTH_FAILED` | Utilisateur ou mot de passe refusé | Vérifie les identifiants (nouvelle tentative dans 5 min) |
| `AUTH_UNSUPPORTED` | Méthode d'authentification non gérée, ou mot de passe `caching_sha2_password` demandé sur un TLS non vérifié (seul cas rejouable) | Applique l'`ALTER USER` donné par le message ; dans le second cas, passe en `sslmode=verify-ca` |
| `RUNTIME_UNSUPPORTED` | Le pilote tourne sous un Node plus ancien que 22 | Mets à jour FXServer (12913 ou plus) |

## Pool et délais

| Code | Cause | Que faire |
|---|---|---|
| `POOL_TIMEOUT` | Aucune connexion libre dans `acquireTimeout`, ou quota de transactions interactives atteint | Raccourcis les requêtes longues, augmente `poolSize` |
| `POOL_BUSY` | Plus de `maxWaiting` requêtes en attente | Le serveur est surchargé : réduis la charge |
| `POOL_CLOSED` | La ressource `orvexorm` s'arrête | — |
| `CONNECTION_LOST` | Connexion coupée pendant la requête | La requête a pu s'appliquer : vérifie avant de recommencer |
| `QUERY_TIMEOUT` | Requête plus longue qu'`orvex_query_timeout` ; elle est annulée sur le serveur | Une écriture a pu s'appliquer : vérifie avant de recommencer |
| `RESULT_TOO_LARGE` | Résultat au-delà de `maxRows` ou `maxResultBytes` (une ligne seule de plus de 64 Mio donne plutôt `PROTOCOL_ERROR`) | Pagine (`paginate`, `chunkById`) |

## Requêtes

| Code | Cause |
|---|---|
| `PARAMS_INVALID` | Paramètres incorrects : nombre de `?` différent du nombre de valeurs, table imbriquée, `NaN`, plus de 65 535 paramètres, `?` et `$n` mêlés |
| `STATEMENT_UNSUPPORTED` | Instruction de contrôle de transaction ou de verrou (`BEGIN`, `COMMIT`, `SAVEPOINT`, `LOCK TABLES`...), refusée pour une requête seule, dans un lot et dans une transaction interactive ; requête qui ne peut pas être préparée ; ou procédure qui laisse sa transaction ouverte (`START TRANSACTION` sans `COMMIT`), dont les écritures sont annulées |
| `PROTOCOL_ERROR` | Réponse illisible du serveur, ou message de plus de 64 Mio (une ligne de résultat, par exemple) ; la connexion est fermée |
| `SYNTAX_ERROR` | Erreur de syntaxe SQL |
| `UNDEFINED_TABLE` | Table inconnue |
| `UNDEFINED_COLUMN` | Colonne inconnue |
| `DUPLICATE_OBJECT` | Table, index ou contrainte qui existe déjà |
| `PERMISSION_DENIED` | Droits insuffisants de l'utilisateur SQL ; ou une ressource autre qu'`orvexorm` a appelé l'export `queryLog`, réservé au Studio ([Journal des requêtes](/docs/guides/studio#journal-des-requêtes)) |
| `DB_ERROR` | Autre erreur de la base, sans code plus précis |
| `INTERNAL_ERROR` | Erreur inattendue dans le pilote lui-même (un bug : signale-le) |

## Données et contraintes

| Code | Cause |
|---|---|
| `UNIQUE_VIOLATION` | Valeur en double sur une clé primaire ou unique |
| `FOREIGN_KEY_VIOLATION` | Clé étrangère sans ligne correspondante, ou ligne encore référencée |
| `NOT_NULL_VIOLATION` | `NULL` dans une colonne `NOT NULL` |
| `CHECK_VIOLATION` | Contrainte `CHECK` non respectée (une valeur hors d'un `enum` sur PostgreSQL, par exemple) |
| `DATA_TOO_LONG` | Texte trop long pour la colonne |
| `OUT_OF_RANGE` | Nombre hors des bornes de la colonne, ou autre valeur que le serveur classe sous le SQLSTATE `22003` (une géométrie illisible, erreur 1416 sur MySQL et MariaDB) |
| `INVALID_VALUE` | Valeur que la colonne refuse (date ou nombre mal formé) |

## Concurrence et transactions

| Code | Cause | Que faire |
|---|---|---|
| `DEADLOCK` | Interblocage détecté par la base ; la transaction est annulée | Recommence toute la transaction (l'option `retries` de `OrvexORM.interactive` le fait pour toi) |
| `SERIALIZATION_FAILURE` | Conflit en isolation `SERIALIZABLE` ou `REPEATABLE READ` | Recommence toute la transaction (l'option `retries` de `OrvexORM.interactive` le fait pour toi) |
| `LOCK_TIMEOUT` | Verrou attendu trop longtemps | Raccourcis les transactions qui tiennent ce verrou |
| `TX_ABORTED` | Requête envoyée après une erreur dans une transaction interactive, ou `COMMIT` après un `createMany` arrêté en route | Laisse la transaction s'annuler |
| `COMMIT_UNKNOWN` | Pas de réponse du serveur au `COMMIT` (connexion perdue, délai dépassé, pilote qui ne répond plus), ou instruction qui a validé d'elle-même la transaction d'un lot ou d'une transaction interactive (DDL sur MySQL et MariaDB, même en échec ou bloqué trop longtemps par un verrou) : on ne sait pas ce qui est écrit | Vérifie en base avant de recommencer |
| `SESSION_EXPIRED` | Transaction interactive plus longue qu'`orvex_transaction_timeout` ; elle a été annulée | Raccourcis la fonction |
| `SESSION_BUSY` | Deux requêtes en même temps sur la même transaction interactive | Une requête à la fois |
| `SESSION_FOREIGN` | Une ressource utilise la transaction d'une autre | — |
| `SESSION_NOT_FOUND` | Transaction interactive inconnue | — |

## Côté Lua seulement

| Code | Cause | Que faire |
|---|---|---|
| `THREAD_REQUIRED` | Appel à la base hors d'un thread, levé avant que l'appel n'atteigne le pilote : rien n'est envoyé à la base | Appelle depuis `CreateThread`, un handler d'événement ou de commande |
| `DRIVER_NOT_LOADED` | Les exports de `orvexorm` sont absents | Démarre `orvexorm` avant ta ressource ; vérifie FXServer 12913 ou plus et Node 22 dans la console |
| `DRIVER_UNRESPONSIVE` | Le pilote n'a pas répondu à temps, ou `orvexorm` s'est arrêtée pendant l'appel | Regarde la console de `orvexorm` ; une écriture a pu s'appliquer |

Les erreurs de l'ORM lui-même (validation d'un modèle, `where` vide, champ inconnu) sont des chaînes qui commencent par `[OrvexORM]`, sans code. Le Studio a ses propres codes HTTP, décrits dans [Studio](/docs/guides/studio).

## Événement d'erreur

Chaque requête qui échoue sur une erreur typée déclenche aussi l'événement serveur local `orvexorm:error`, dans la ressource qui l'a envoyée. Une ressource de journalisation peut ainsi recueillir toutes les erreurs de base du serveur (Discord, Loki, un fichier) sans toucher aux autres ressources.

```lua
AddEventHandler("orvexorm:error", function(event)
    if event.resource ~= GetInvokingResource() then return end -- déclenché par une autre ressource
    print(("[db] %s dans %s après %s ms (retryable : %s)")
        :format(event.code, event.resource, event.durationMs, tostring(event.retryable)))
end)
```

| Champ | Contenu |
|---|---|
| `code` | Code stable de l'erreur (`UNIQUE_VIOLATION`, `QUERY_TIMEOUT`...) |
| `resource` | Ressource qui a envoyé la requête |
| `durationMs` | Durée de l'appel en ms, vue depuis la ressource appelante |
| `retryable` | Le même que sur l'erreur |

L'événement ne porte rien d'autre : ni SQL, ni paramètre, ni message, ni `dbMessage`, puisque n'importe quelle ressource du serveur peut l'écouter.

- Sont couverts les modèles, le SQL brut, les lots de `ORM.transaction` (qui renvoient `false` au lieu de lever) ainsi que les requêtes, le `BEGIN` et le `COMMIT` de `ORM.interactive`. Une erreur rattrapée par `pcall` part aussi : l'ORM ne sait pas quelle erreur tu attendais.
- Une erreur sans code (validation de l'ORM, pilote maison qui lève une chaîne) ne déclenche rien.
- Un handler qui plante ne change pas l'erreur que reçoit l'appelant.
- N'importe quelle ressource du serveur peut déclencher `orvexorm:error` avec `TriggerEvent`. Le vrai événement vient de la ressource nommée dans `resource` : compare-la à `GetInvokingResource()`, comme ci-dessus.
- N'écris pas dans la base depuis le handler. Si la base tombe, chaque écriture ratée déclencherait un nouvel événement, en boucle.

`set orvex_error_events false` coupe l'événement ; l'ORM relit la convar au plus une fois par seconde. Voir [les convars](/docs/guides/connection#les-convars).
