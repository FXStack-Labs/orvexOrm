# 0007. Dates en millisecondes et recherches insensibles à la casse partout

Statut : accepté (2026-11-21)

## Contexte

Avec oxmysql, `DATETIME`/`TIMESTAMP`/`DATE` arrivent en millisecondes (`new Date(str).getTime()`, donc en heure locale de Node), et `Serializer.decode` en dépend. Les collations MySQL/MariaDB par défaut sont insensibles à la casse (et aux accents) ; PostgreSQL est sensible à la casse. Le Lua écrit les horodatages en UTC (`utils/helpers.lua:51`) mais les relit en heure locale : incohérence déjà présente en 1.x.

## Décision

**Dates**
- Le pilote renvoie toute date en millisecondes (nombre), sur les trois bases.
- `DATETIME` et `timestamp` sans fuseau sont interprétés selon l'option `timezone`, `local` par défaut (compatible oxmysql) ; `timezone=utc` corrige l'écart pour qui l'active. `DATE` = minuit dans ce fuseau. `TIME` reste une chaîne.
- Sur PG, `TimeZone` est envoyé au démarrage pour aligner le serveur.
- Amendement (revue ARGUS A-14, 2026-11-22) : sur MySQL et MariaDB, avec `timezone=utc` ou un décalage, le pilote envoie `SET time_zone = ?` (`+00:00` ou le décalage, en paramètre lié) à l'ouverture de chaque connexion. Un `TIMESTAMP` est rendu par le serveur dans ce fuseau, donc relu à son vrai instant même quand le `time_zone` du serveur n'est pas UTC. Avec `local` (le défaut), la session garde le `time_zone` du serveur, comme oxmysql. Test : `driver/tests/conformance/timezone-session.test.ts`, serveur réglé sur `-05:00`, sans `SET` de l'appelant.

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
