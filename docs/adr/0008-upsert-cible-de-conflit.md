# 0008. Upsert : cible de conflit par défaut sur la clé primaire

Statut : accepté (2026-11-21)

## Contexte

L'upsert 1.x émet `INSERT … ON DUPLICATE KEY UPDATE c = VALUES(c)`, qui réagit à **toute** clé unique. PostgreSQL exige une cible explicite : `ON CONFLICT (cols) DO UPDATE SET c = EXCLUDED.c`. MariaDB ne connaît pas l'alias `AS new` de MySQL 8.0.19+.

## Décision

- `M.upsert(data, { conflict = { "steam_id" } })` ; par défaut, `conflict = { clé primaire du modèle }`. Les colonnes de `conflict` sont exclues des colonnes mises à jour.
- MySQL/MariaDB : forme `VALUES()` conservée pour les deux (dépréciée sur MySQL 8.0.20+, encore acceptée [à vérifier sur 8.4/9.x]) ; liste de mise à jour vide → `UPDATE pk = pk`. `conflict` ne peut pas y être imposé.
- PostgreSQL : `ON CONFLICT ("pk") DO UPDATE SET … = EXCLUDED.…`, ou `DO NOTHING` si rien à mettre à jour.
- `tx:upsert(table, data, opts)` sans modèle : `opts.conflict` obligatoire sur PG (erreur claire), ignoré sur MySQL.
- `M.upsert` continue de renvoyer `true` : le compte brut (1 ou 2 sur MySQL, 1 sur PG) n'est jamais exposé.
- État au 2026-12-08 : la forme `VALUES()` est vérifiée sur MySQL 8.4 (corpus SQL du cœur rejoué sur `mysql84` par `driver/tests/integration/corpus.test.ts`, en local et en CI ; plan, hypothèses levées en J7). Aucun serveur MySQL 9.x n'est testé.

## Conséquences

- Même appel sur les trois bases dans le cas courant.
- Écart documenté : sur MySQL/MariaDB, une autre clé unique peut déclencher la mise à jour. Pour en limiter l'effet, `conflict` doit être un tableau non vide, et une cible sans la clé primaire refuse des données qui la contiennent (revue J7).
