# OrvexORM : contexte du domaine (brouillon 2.0)

Vocabulaire commun pour le code, les docs, les ADR et les discussions. Un terme défini ici s'emploie avec ce sens et pas un autre.

## Connexion

**Pilote** (`OrvexDriver`, `driver/`)
: Code TypeScript qui vit dans la ressource `orvexorm` et parle le protocole réseau de la base. Côté Lua, `database/driver.lua` est sa façade. À ne pas confondre avec l'ancien « AutoDriver » 1.x, qui déléguait à oxmysql ou mysql-async.

**Bundle**
: Fichier `dist/orvex-driver.js`, construit par Bun depuis `driver/` et commité. C'est lui que FXServer charge.

**Pont**
: Passage Lua ↔ JS par les exports de `orvexorm`, sérialisé en msgpack dans les deux sens.

**Enveloppe**
: Réponse de chaque export : `{ ok = true, value }` ou `{ ok = false, error }`. Une promesse exportée n'est jamais rejetée.

**Chaîne de connexion**
: Valeur de la convar `orvex_connection_string` (repli `mysql_connection_string`), en URL ou en forme clé=valeur. Son schéma fixe le dialecte.

**Hôte local**
: `localhost`, `127.0.0.1`, `::1` ou un socket local, après normalisation, et confirmé par l'adresse réellement connectée. Tout le reste est un **hôte distant**.

**Politique TLS**
: Règle qui décide du chiffrement : aucun par défaut pour un hôte local, obligatoire pour un hôte distant, jamais de repli en clair. Modes `verify-full` (défaut), `verify-ca`, `require` (chiffré sans vérification).

**Pool**
: Ensemble de connexions ouvertes et réutilisées par le pilote, propriété de la ressource `orvexorm`.

**Disjoncteur**
: État du pool qui, après plusieurs échecs de connexion consécutifs, fait échouer les requêtes tout de suite au lieu de les faire attendre.

**Attente de démarrage**
: Délai (`orvex_boot_wait_ms`) pendant lequel les requêtes attendent la toute première connexion réussie.

**Propriétaire**
: Ressource FiveM qui a fait l'appel, lue par `GetInvokingResource()` à l'entrée de l'export (ou `orvexorm` si l'appel vient d'elle-même).

## Bases et SQL

**Dialecte** (`OrvexDialect`)
: Table Lua de fonctions pures qui produit le SQL propre à une famille de bases : `mysql` (MySQL et MariaDB) ou `postgres`. Porté par `adapter.dialect`.

**Variante** (`flavor`)
: Moteur réel derrière un dialecte (`mysql`, `mariadb`, `postgres`), lu au handshake. Ne sert qu'au DDL et aux écarts de version.

**SQL canonique**
: SQL écrit par le cœur Lua, avec des placeholders `?` et des identifiants cités par le dialecte. C'est la forme vue par le cache, les hooks et les journaux.

**Réécriture des placeholders**
: Conversion de `?` en `$1…$n`, faite uniquement par le pilote pour PostgreSQL. `??` donne un `?` littéral.

**Nombre de paramètres** (`n`)
: Nombre de valeurs attendues, transmis explicitement, parce que msgpack perd les `nil` de fin de table.

**Lignes trouvées** (`affectedRows`)
: Nombre de lignes qui correspondent à la condition d'un `UPDATE` ou `DELETE`, même si leur valeur n'a pas changé. Même sens sur les trois bases.

**Lignes changées** (`changedRows`)
: Lignes dont la valeur a réellement changé. Fourni par MySQL/MariaDB seulement (`null` sur PostgreSQL).

**Cible de conflit** (`conflict`)
: Colonnes dont l'unicité déclenche la mise à jour dans un upsert. Par défaut, la clé primaire du modèle. Imposée sur PostgreSQL (`ON CONFLICT`), non applicable sur MySQL/MariaDB (`ON DUPLICATE KEY` réagit à toute clé unique).

**Recherche insensible à la casse**
: `LIKE` et égalité sur colonne `string` qui ignorent la casse sur les trois bases (`ILIKE` et `LOWER()` sur PostgreSQL). Une colonne `exact_string` en est exclue.

**Description de colonne** (`OrvexColumnSpec`)
: Donnée produite par `TableBuilder`/`Columns` (nom, type logique, longueur, nullabilité, défaut…), que seul le dialecte transforme en DDL.

**Introspection normalisée** (`OrvexColumnInfo`)
: Description d'une colonne existante, de même forme quelle que soit la base, utilisée par `ORM.introspect` et le Studio.

**Golden**
: SQL attendu, par dialecte, rangé dans `tests/golden/*.json` et comparé exactement par les suites de génération SQL.

**Corpus SQL**
: SQL produit par les suites Lua, rejoué par la CI du pilote contre de vrais serveurs, sur les tables des modèles de chaque suite, pour vérifier sa syntaxe et le typage de ses paramètres.

**Texte exact** (`exact_string`)
: Colonne texte comparée avec sa casse sur les trois bases, sans `LOWER()` ni `ILIKE` sur PostgreSQL. Pour les jetons, clés, hachages et licences.

## Transactions

**Transaction en lot**
: `ORM.transaction` : requêtes connues d'avance, envoyées ensemble, tout ou rien. Retour `(success, partiallyCommitted, cause)`, avec `partiallyCommitted` toujours faux avec le pilote intégré ; il ne peut être vrai qu'en mode non atomique (pilote personnalisé sans `transaction`, adaptateur créé avec `allowNonAtomicTransactions`).

**Transaction interactive**
: Transaction où le code Lua lit, décide puis écrit, sur une même connexion, jusqu'au commit ou au rollback.

**Session**
: Côté pilote, l'état d'une transaction interactive : identifiant aléatoire, propriétaire, connexion épinglée, échéance, état (`open`, `busy`, `failed`, `closing`). Une fois finie, la session laisse une pierre tombale qui garde sa raison de fin (`closed`, `expired`, `ownerStopped`).

**Connexion épinglée**
: Connexion retirée du pool et réservée à une session jusqu'à sa fin.

**Timeout dur**
: Durée maximale d'une session (`orvex_transaction_timeout`, 30 s par défaut), au-delà de laquelle le pilote annule et fait un ROLLBACK.

**Pierre tombale**
: Trace temporaire d'une session fermée, pour répondre `SESSION_EXPIRED` plutôt que `SESSION_NOT_FOUND`.

**Session avortée**
: Session qui a reçu une erreur sur une requête acceptée (erreur SQL, paramètres invalides, instruction refusée, commit implicite) : toute requête suivante échoue en `TX_ABORTED`, seul `rollback` est accepté. Un refus à l'entrée (`SESSION_BUSY`, `TX_ABORTED`) ne l'avorte pas. Même règle sur les trois bases.

**Modèle lié** (`tx:model(M)`)
: Copie d'un modèle dont les requêtes passent par la session d'une transaction interactive, sans lecture du cache. Seul un modèle lié accepte `lockForUpdate()`.

**Quota de sessions**
: Nombre de sessions ouvertes en même temps : 2 par ressource et `poolSize - 2` en tout. Au-delà, `begin` attend une place puis échoue en `POOL_TIMEOUT`.

**Commit incertain** (`COMMIT_UNKNOWN`)
: Perte de connexion pendant un `COMMIT` : on ne sait pas si les données sont écrites.

## Erreurs et observabilité

**Code d'erreur**
: Identifiant stable (`UNIQUE_VIOLATION`, `QUERY_TIMEOUT`, `TLS_REQUIRED`…) porté par toute erreur du pilote, indépendant de la base.

**Erreur typée** (`OrvexDbError`)
: Table Lua levée par `database/driver.lua`, avec `code`, `message`, éventuellement `dbMessage`, `sqlState`, `constraint`, `retryable`, et un `__tostring` au format `"[OrvexORM] CODE: message"`.

**Message serveur** (`dbMessage`)
: Texte brut renvoyé par la base, qui peut contenir des valeurs : jamais journalisé (le journal de l'ORM retire la clé, mode debug compris), jamais envoyé au navigateur ; seul l'appelant le lit sur l'erreur.

**Requête lente**
: Requête dont la durée atteint `orvex_slow_query_ms` (désactivé à 0, la valeur par défaut) : l'adaptateur la journalise avec un extrait de 80 caractères du SQL, jamais ses paramètres.

**Chien de garde**
: Échéance côté Lua qui libère un thread si le pilote ne répond pas (`DRIVER_UNRESPONSIVE`).

**Annulation**
: Arrêt côté serveur d'une requête qui dépasse son délai : `KILL QUERY` (MySQL/MariaDB) ou `CancelRequest` (PostgreSQL).
