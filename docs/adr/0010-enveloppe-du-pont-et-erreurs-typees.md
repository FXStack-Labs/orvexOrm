# 0010. Enveloppe du pont Lua↔JS et erreurs typées

Statut : accepté (2026-11-21)

## Contexte

Un export JS qui renvoie une promesse est attendu côté Lua par `Citizen.Await`. Le sort d'un rejet à travers `__cfx_async_retval` n'est pas garanti (au mieux une chaîne, code perdu). msgpack perd les `nil` en fin de table, ne transporte pas `BigInt`, transforme `Date` en map vide et arrondit les entiers > 2^53. Un export qui ne répond jamais bloque un thread Lua pour toujours.

## Décision

- Chaque export se résout toujours en `{ ok = true, value }` ou `{ ok = false, error = { code, message, dbMessage?, retryable, sqlState?, dbCode?, constraint?, index? } }`. La partie synchrone est dans un `try`.
- `message` ne contient pas de valeurs ; le texte du serveur va dans `dbMessage`, journalisé seulement en debug, jamais renvoyé par le Studio.
- Paramètres : nombre explicite `n` ; le pilote accepte un tableau ou une map indexée à 1. Côté Lua, les entiers hors ±2^53 sont envoyés en chaîne.
- Côté Lua, `database/driver.lua` lève une table avec `__tostring` → `"[OrvexORM] CODE: message"` ; `OrvexDriver.errorCode(err)` et `isQueryTimeout(err)` restent. Un chien de garde (repris de `watchAwait`) répond `DRIVER_UNRESPONSIVE` si le pilote ne répond pas à temps ; « No such export » devient `DRIVER_NOT_LOADED`.
- Codes d'erreur stables, listés dans le plan (§2.4) ; `retryable` est informatif, le pilote ne rejoue jamais une requête. Seule exception côté Lua, à la demande de l'appelant : l'option `retries` de `ORM.interactive` (amendement du 2026-12-18 de l'ADR 0006).
- Amendement (revue ARGUS A-09 et A-16, 2026-11-22) : les écritures en plusieurs requêtes gardent l'erreur typée. `OrvexDriver:transaction` (donc `Adapter:transaction`, `tx:commit()` et `ORM.transaction`) renvoie en quatrième valeur l'`OrvexDbError` de la requête qui a échoué ; `createMany` et `createWith` lèvent une `OrvexDbError` du même code. `OrvexDriver.isOutcomeUnknown(err)` reconnaît `QUERY_TIMEOUT`, `COMMIT_UNKNOWN` et `DRIVER_UNRESPONSIVE` : quand le `COMMIT` lève une de ces erreurs (un `QUERY_TIMEOUT` survenu hors d'une requête du lot, donc sans `index`), rien n'est compensé ni rejoué. Un `QUERY_TIMEOUT` d'une requête du lot (avec `index`) est une erreur connue : le lot a été annulé, `tx:commit()` renvoie `false` et `createWith` supprime les lignes créées.
- État au 2026-12-08 : `dbMessage` n'est jamais journalisé, mode debug compris. Le journal de l'ORM retire la clé de toute ligne (`DROPPED_KEYS` de `utils/logger.lua`, test « logs never carry dbMessage » de `tests/test_slow_query.lua`) ; seul l'appelant le lit sur l'erreur (`CONTEXT.md`, « Message serveur »).

## Conséquences

- Le code d'erreur survit au pont ; `tostring(err)`, `error(err, 0)` et le Logger continuent de fonctionner.
- Rupture : les erreurs sont levées au lieu de renvoyer `nil` ; le code qui comparait du texte doit passer par `code`.
