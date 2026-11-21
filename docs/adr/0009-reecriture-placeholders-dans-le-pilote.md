# 0009. Réécriture des placeholders `?` → `$n` dans le pilote uniquement

Statut : accepté (2026-11-21)

## Contexte

Le Lua écrit du SQL en `?` (builder, `ORM.raw`, Studio). PostgreSQL attend `$1…$n`. Les plans candidats plaçaient la réécriture dans l'adapter Lua, dans le pilote, ou au rendu du builder. Deux réécritures en série casseraient `??` ; deux lexers peuvent diverger, et un `?` mal compté décale les valeurs (faille d'autorisation sans injection). `lib/import.lua` donne à chaque ressource son propre ORM : un cache par ressource.

## Décision

- Un seul lieu de réécriture : `driver/src/protocol/placeholders.ts`, appliqué aux requêtes PostgreSQL. MySQL reçoit le texte tel quel.
- Le lexer ignore `'…'`, `E'…'`, `"…"`, `$tag$…$tag$`, `--`, `/* */` imbriqués. `??` → `?` littéral, y compris dans du SQL déjà en `$n` (seul moyen d'y écrire l'opérateur `?` de `jsonb`). SQL déjà en `$n` sans `?` → inchangé par ailleurs. Mélange → `PARAMS_INVALID`. Nombre de `?` ≠ `n` → `PARAMS_INVALID` avec les deux nombres. Résultat en cache LRU.
- `standard_conforming_strings=on` est imposé à la connexion, pour que le lexer et le serveur découpent le SQL de la même façon.
- Le lexer Lua (`utils/sql_lexer.lua`) ne réécrit jamais ; il sert à `writtenTables`, `sqlVerb`, `quoteColumnList`.

## Conséquences

- Couvre aussi les appels directs à `exports.orvexorm:query` et le Studio.
- Les clés de cache Lua, `writtenTables` et les hooks voient toujours la forme canonique.
- Les journaux Lua affichent le SQL en `?`, pas le texte envoyé à PG.
