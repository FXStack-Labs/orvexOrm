# 0002. Trois bases dans la 2.0, avec une couche Dialect côté Lua

Statut : accepté (2026-11-21)

## Contexte

Le cœur Lua contient 221 sites spécifiques à MySQL (111 faciles, 91 moyens, 19 difficiles) : backticks codés en dur, `LIMIT` sans `OFFSET`, `ON DUPLICATE KEY`, `insertId`, DDL, `DESCRIBE`, parsing du SQL pour l'invalidation du cache, tests qui comparent du SQL MySQL exact. La 2.0 doit livrer MySQL 8+, MariaDB 10.4+ (XAMPP) et PostgreSQL 14+ en même temps, sans report de PostgreSQL.

## Décision

- Un objet **Dialect** par famille : `database/dialects/mysql.lua` (MySQL et MariaDB) et `database/dialects/postgres.lua`. Ce sont des tables de fonctions pures, sans accès à la base : identifiants, pagination, tri des NULL, `RETURNING`, upsert, recherche insensible à la casse, conversion des booléens, casts de paramètres, DDL à partir de descriptions de colonnes, introspection normalisée, table de suivi des migrations, capacités.
- `adapter.dialect` est la seule source : Builder, Model, Transaction, Migration et Studio le lisent depuis l'adapter qu'ils ont déjà. Pas de globale « dialecte courant ».
- Le dialecte vient du schéma de l'URL, lu de façon synchrone dans la convar, puis vérifié contre `info().dialect` du pilote à `ORM.ready()`.
- MySQL et MariaDB partagent le même dialecte DML. La variante (`flavor`) et la version, lues au handshake, ne servent qu'au DDL (par exemple `CHANGE COLUMN` avant MariaDB 10.5.2).
- Le SQL Lua reste canonique en `?` ; la conversion en `$n` est faite par le pilote (ADR 0009).
- Refactor sans casser MySQL : instantané du SQL émis par toutes les suites, diff vide à chaque étape sauf changement voulu ; `Result.fromLegacy` permet de basculer le Lua avant que le pilote existe.

## Conséquences

- Le cœur Lua et le pilote avancent en parallèle jusqu'à la bascule.
- Tests : goldens JSON `{mysql, postgres}` pour les suites de génération SQL, suites de comportement en MySQL plus des suites PG ciblées, rejeu du corpus SQL Lua contre les vrais serveurs.
- Écarts qui restent et se documentent : accents (collations MySQL/MariaDB insensibles, PG non), identifiants sensibles à la casse en SQL brut PG, `ON DUPLICATE KEY` qui réagit à toute clé unique, SQL brut non traduit.
- `ORM.introspect` et le Studio passent à une forme normalisée (rupture).

## Mise à jour J9 (2026-11-22)

La bascule J9 a retiré les outils de transition prévus ici. `Result.fromLegacy` a disparu avec l'AutoDriver 1.x : un pilote personnalisé fournit `run` pour `adapter:run()`. Le filet de capture (`tests/tools/capture_sql.lua`, `sql_baseline.txt`) est remplacé par les goldens `tests/golden/*.json`, qui épinglent le SQL des deux dialectes.
