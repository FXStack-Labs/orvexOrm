# 0007. Dates en millisecondes et recherches insensibles à la casse partout

Statut : accepté (2026-11-21)

## Contexte

Avec oxmysql, `DATETIME`/`TIMESTAMP`/`DATE` arrivent en millisecondes (`new Date(str).getTime()`, donc en heure locale de Node), et `Serializer.decode` en dépend. Les collations MySQL/MariaDB par défaut sont insensibles à la casse (et aux accents) ; PostgreSQL est sensible à la casse. Le Lua écrit les horodatages en UTC (`utils/helpers.lua:51`) mais les relit en heure locale : incohérence déjà présente en 1.x.

## Décision

**Dates**
- Le pilote renvoie toute date en millisecondes (nombre), sur les trois bases.
- `DATETIME` et `timestamp` sans fuseau sont interprétés selon l'option `timezone`, `local` par défaut (compatible oxmysql) ; `timezone=utc` corrige l'écart pour qui l'active. `DATE` = minuit dans ce fuseau. `TIME` reste une chaîne.
- Sur PG, `TimeZone` est envoyé au démarrage pour aligner le serveur.
- Amendement (revue ARGUS A-14, 2026-11-22) : sur MySQL et MariaDB, avec `timezone=utc` ou un décalage, le pilote envoie `SET time_zone = '<décalage>'` (`+00:00` ou le décalage) à l'ouverture de chaque connexion. Un `TIMESTAMP` est rendu par le serveur dans ce fuseau, donc relu à son vrai instant même quand le `time_zone` du serveur n'est pas UTC. Avec `local` (le défaut), la session garde le `time_zone` du serveur, comme oxmysql. Test : `driver/tests/conformance/timezone-session.test.ts`, serveur réglé sur `-05:00`, sans `SET` de l'appelant.
- Précisions (revue G2 de A-14, 2026-11-22) :
  - **Valeur écrite dans le SQL, par exception.** Le décalage n'est pas un paramètre lié : il est d'abord contrôlé contre le motif fixe `^[+-]\d{2}:\d{2}$` (`sessionTimeZone`), puis écrit entre apostrophes dans une requête du protocole texte. Aucune autre valeur ne peut l'atteindre, et la requête n'occupe pas de place dans le cache des instructions préparées. C'est la seule exception à la règle « jamais de valeur interpolée dans le SQL ».
  - **Plage acceptée par le serveur.** La configuration accepte un décalage de `-14:59` à `+14:59`, mais MariaDB n'accepte que `-12:59..+13:00` et MySQL 8.0.19+ que `-13:59..+14:00` (mesuré sur MariaDB 10.4 et 11.4, MySQL 8.0 et 8.4). Un décalage refusé (erreur serveur 1298, par exemple `+14:00` sur MariaDB) donne `CONFIG_INVALID` à l'ouverture, avec la plage du serveur dans le message : le disjoncteur le traite comme permanent et `ORM.ready` s'arrête tout de suite, au lieu de réessayer sans fin. Le décodage local seul (comportement d'avant A-14) n'est pas retenu : il relirait faux les `TIMESTAMP` d'un serveur qui n'est pas en UTC. Test : `driver/tests/conformance/timezone-session.test.ts`.
  - **Fonctions du serveur.** Le fuseau de session vaut aussi pour `NOW()`, `CURRENT_TIMESTAMP`, `CURDATE()` et les valeurs par défaut `DEFAULT CURRENT_TIMESTAMP` des colonnes `DATETIME` : avec `timezone=utc` sur un serveur qui n'est pas en UTC, elles écrivent désormais l'heure UTC, et non plus l'heure locale du serveur. Les lignes `DATETIME` écrites avant la mise à jour restent en heure locale : une même colonne peut alors mêler deux fuseaux. La note de migration du CHANGELOG et le guide de connexion le signalent.
- État au 2026-12-08 : `timezone=utc` ne corrige l'écart que pour les millisecondes brutes (`ORM.raw`, `ORM.query`). Avec les modèles, il faut garder `local` : `Serializer.decode` (`utils/serializer.lua`) relit les dates en heure locale, alors que `Helpers.nowUtc` les écrit en UTC. Avec `utc` sur une machine qui n'est pas en UTC, une date de modèle reviendrait décalée de l'offset de la machine, et ce décalage serait réécrit à la sauvegarde suivante. Le guide de connexion et le guide de migration le disent. Une option UTC propre aux modèles est reportée (registre de `docs/plan-2.0.md`, point 13).

**Casse**
- `LIKE`/`NOT LIKE` du builder → `ILIKE … ESCAPE '!'` sur PG ; la recherche texte du Studio passe par `CAST(col AS TEXT) ILIKE ?`.
- Égalité (`=`, `!=`, `IN`) sur PG : `LOWER(col) = LOWER(?)` pour les colonnes déclarées `string` avec une valeur chaîne. Clés primaires et colonnes non texte restent en `=`.
- Pour garder l'index et l'unicité au comportement MySQL, une colonne `string` indexée ou `unique` crée sur PG un index `(LOWER(col))` ; l'introspection relit en `exact_string` une colonne texte sous un index unique sans `LOWER` (l'index respecte la casse, le modèle aussi) et la signale dans `caseSensitiveUnique`.
- MySQL/MariaDB : collation utf8mb4 du pilote (255 MySQL 8, 45 MariaDB), comportement inchangé.

## Conséquences

- Les scripts qui lisent les dates ne cassent pas.
- Les tests vérifient un serveur dont `time_zone` diffère du fuseau de Node.
- L'insensibilité aux accents reste propre à MySQL/MariaDB : écart documenté.
- Les identifiants sensibles (licences, jetons) seraient comparés sans casse : le type de champ `exact_string` (et `caseSensitive = true` dans une description de colonne) les en exclut, sans `LOWER()` ni `ILIKE` sur PostgreSQL et en `utf8mb4_bin` sur MySQL (ajout de la revue J7).
- `LIKE` sur une colonne non déclarée `string` passe par `CAST(col AS TEXT) ILIKE` sur PostgreSQL, comme MySQL qui compare le texte d'un nombre.
