# Résultats du spike S1 (FXServer réel)

Exécuté le 2026-11-21 sur **FXServer-master v1.0.0.38435 linux** (Node 22.23.4, LuaGLM 5.4), avec les ressources de `tests/fivem/`.

## Critères J0

| Critère | Résultat |
|---|---|
| `ensure orvexorm` affiche la version | OK : `[OrvexORM] v2.0.0-dev loaded — ready to use` |
| Consommateur via `@orvexorm/lib/import.lua` → `exports.orvexorm:ping()` | OK : `{ok=true, value={latencyMs=0}}`, « critère J0 : OK » |
| Aucun `.js` exécuté chez le consommateur | OK : aucune erreur au démarrage d'`orvex-j0-consumer` |
| Latence du pont ≤ export `echo` équivalent | OK : JS `echo` 0,022 ms en moyenne, `echoAsync` 0,089 ms, export Lua de référence 0,044 ms |

## Conséquences pour le pilote (à appliquer en J3/J4)

1. **Entiers Lua au-delà de 2^53** : ils arrivent en JS comme flottants arrondis (`math.maxinteger` → 9223372036854776000). `ensureBindableParams` doit les envoyer en **chaîne** (prévu).
2. **Tables à trous** : `{1, nil, 3}` arrive en JS comme un **objet** `{1:…, 3:…}` ; un `nil` final disparaît. `readParams(raw, n)` doit accepter tableau **et** map indexée à 1, avec `n` explicite (prévu).
3. **`-0.0`** devient l'entier `0`. Sans conséquence.
4. **Chaînes binaires Lua → JS : les octets non UTF-8 sont corrompus** (`\xff\xfe\x80` arrive en `c3bf c3be c280`). Les `\0` passent. ⇒ Le binaire ne peut **pas** traverser le pont en chaîne brute. `ORM.binary(s)` doit encoder en base64 côté Lua, et le pilote décoder.
5. **`Buffer` / `Uint8Array` JS → Lua** : arrivent en table indexée **à partir de 0**, pas en chaîne. ⇒ Pour garder la décision « BLOB relu en chaîne Lua », le pilote envoie le BLOB en **base64 marqué** et `database/driver.lua` le décode en chaîne Lua binaire (décodeur base64 en Lua pur).
6. **`Date`** arrive en table vide, **`Map`** aussi : le pilote ne renvoie jamais ces types (dates converties en ms, prévu).
7. **`BigInt`** fait échouer l'export entier (« Unsupported type bigint ») : le pilote ne doit **jamais** renvoyer de `BigInt` (BIGINT > 2^53 en chaîne, prévu).
8. **`undefined`, `null`, trous dans un tableau JS** → `nil` / trous côté Lua : `NULL` = clé absente (prévu).
9. **Chaîne JS avec surrogate isolé** → octets faux côté Lua. Le décodage texte doit remplacer les séquences invalides avant l'envoi.
10. **Erreurs** : un `throw` synchrone dans un export arrive côté Lua **sans message** (`nil`) ; une promesse rejetée garde son message. ⇒ L'enveloppe « jamais de throw, jamais de rejet » est indispensable (prévu, ADR 0010).
11. **50 000 lignes** : 290 ms et +34 Mo de mémoire Lua. `maxRows` 50 000 par défaut reste acceptable, mais la doc doit conseiller la pagination.
12. **`console.log` depuis un callback socket** : fonctionne.
13. **`GetInvokingResource()`** : renvoie bien la ressource appelante ; depuis la ressource elle-même, son propre nom.

## Arrêt et redémarrage (tests 5.1 et 5.2)

- `restart` d'une ressource **arrête d'abord ses dépendantes** (la sonde reçoit `onResourceStop` avant `orvex-spike`).
- Les dépendantes **ne redémarrent pas** toutes seules : après `restart orvexorm`, `orvex-j0-consumer` reste arrêtée. ⇒ À documenter dans le guide 2.0 (« après `restart orvexorm`, relancer les ressources qui en dépendent »).
- Un handler `onResourceStop` **async** n'arrive jamais au bout (la ligne `await finished` n'apparaît pas, avec ou sans promesse en attente). ⇒ L'arrêt du pilote doit être **synchrone** (fermeture des sockets sans `await`), comme prévu en §3.5.
- La console du serveur s'arrête par une erreur de segmentation au `quit` sur cet artefact, y compris sans OrvexORM : sans lien avec nos ressources.

## Rapport brut

<!-- orvexspike : début du rapport S1 -->
## Spike S1 : orvex-spike-probe, LuaGLM 5.4, artefact FXServer-master v1.0.0.38435 linux

### Matrice

| cas | envoyé | vu côté JS | reçu | type Lua |
|---|---|---|---|---|
| {} vide | {} | Array(0) [] | {} | table (empty) |
| table à trous | {1, nil, 3} | Object {1: number 1 (safe int), 3: number 3 (safe int)} | {1=1, 3=3} | table (map 2 keys) |
| table à trous (map) | {[1]=1, [3]=3} | Object {1: number 1 (safe int), 3: number 3 (safe int)} | {1=1, 3=3} | table (map 2 keys) |
| nil en fin de table | {1, 2, nil} | Array(2) [number 1 (safe int), number 2 (safe int)] | [1, 2] | table (array 2) |
| table mixte | {1, 2, x=3} | Object {1: number 1 (safe int), 2: number 2 (safe int), x: number 3 (safe int)} | {1=1, 2=2, x=3} | table (map 3 keys) |
| map indexée à 1 | {["1"]="a", ["2"]="b"} | Object {1: string "a" utf8=61, 2: string "b" utf8=62} | {1="a", 2="b"} | table (map 2 keys) |
| math.maxinteger | 9223372036854775807 | number 9223372036854776000 (unsafe int) | 9.2233720368547758e+18 | float |
| math.mininteger | -9223372036854775808 | number -9223372036854776000 (unsafe int) | -9.2233720368547758e+18 | float |
| 23+1 | 9007199254740993 (entier) | number 9007199254740992 (unsafe int) | 9007199254740992.0 | float |
| 23 (float) | 9007199254740992.0 | number 9007199254740992 (unsafe int) | 9007199254740992.0 | float |
| -0.0 | -0.0 | number -0 | 0 | integer |
| NaN | 0/0 | number NaN | nan | float |
| inf | math.huge | number Infinity | inf | float |
| -inf | -math.huge | number -Infinity | -inf | float |
| non UTF-8 | bytes "\xff\xfe\x80" | string "ÿþ" utf8=c3bfc3bec280 | bytes(6) c3bfc3bec280 | string |
| \0 | bytes "a\0b" | string "a\u0000b" utf8=610062 | bytes(3) 610062 | string |
| UTF-8 valide | "é€😀" | string "é€😀" utf8=c3a9e282acf09f9880 | bytes(9) c3a9e282acf09f9880 | string |
| ORM.NULL | table vide + métatable | Array(0) [] | {} | table (empty) |
| booléen | false | boolean false | false | boolean |
| table imbriquée | {a={b={1}}} | Object {a: Object {b: Array(1) [number 1 (safe int)]}} | {a={b={…}}} | table (map 1 keys) |
| JS Date | make("date") | Date 2026-11-21T12:34:56.789Z | {} | table (empty) |
| JS BigInt 10n | make("bigint") | bigint 10n | ERREUR :   An error occurred while calling export `make` in resource `orvex-spike`:   nil  --- | erreur (string) |
| JS BigInt 23-1 | make("bigintHuge") | bigint 9223372036854775807n | ERREUR :   An error occurred while calling export `make` in resource `orvex-spike`:   nil  --- | erreur (string) |
| JS Buffer [0, 255, 0x80] | make("buffer") | Buffer(3) 00ff80 | {0=0, 1=255, 2=128} | table (map 3 keys) |
| JS Uint8Array [1, 2] | make("uint8array") | Uint8Array(2) 0102 | {0=1, 1=2} | table (map 2 keys) |
| JS undefined | make("undefined") | undefined | nil | nil |
| JS null | make("null") | null | nil | nil |
| JS [1, undefined, 3] | make("arrayWithUndefined") | Array(3) [number 1 (safe int), undefined, number 3 (safe int)] | {1=1, 3=3} | table (map 2 keys) |
| JS [1, null, 3] | make("arrayWithNull") | Array(3) [number 1 (safe int), null, number 3 (safe int)] | {1=1, 3=3} | table (map 2 keys) |
| JS [1, <trou>, 3] | make("sparseArray") | Array(3) [number 1 (safe int), <hole>, number 3 (safe int)] | {1=1, 3=3} | table (map 2 keys) |
| JS {a: 1, b: undefined} | make("objectWithUndefined") | Object {a: number 1 (safe int), b: undefined} | {a=1} | table (map 1 keys) |
| JS -0 | make("negativeZero") | number -0 | 0 | integer |
| JS NaN | make("nan") | number NaN | nan | float |
| JS Infinity | make("infinity") | number Infinity | inf | float |
| JS 23+2 | make("unsafeInteger") | number 9007199254740994 (unsafe int) | 9007199254740994.0 | float |
| JS 0.1 | make("float") | number 0.1 | 0.1 | float |
| JS 1.0 (entier JS) | make("integerFloat") | number 1 (safe int) | 1 | integer |
| JS chaîne "\uD800" | make("loneSurrogate") | string "\ud800" utf8=efbfbd | bytes(4) f0908080 | string |
| JS new Map([[1, 'a']]) | make("map") | Map(1) | {} | table (empty) |
| JS [] | make("emptyArray") | Array(0) [] | {} | table (empty) |
| JS {} | make("emptyObject") | Object {} | {} | table (empty) |
| 50 000 lignes | big(50000) | makeRows(50000) | 50000 lignes en 289.8 ms, +34.4 Mo Lua ; ligne 1 = {active=true, createdAt=1767225600000.0, id=1, identifier="license:0000000000000000000000000000000000000001", money=0, … (6 keys)} | table (map 6 keys) |
| promesse rejetée | fail("boom") | Promise.reject(new Error) | ERREUR :   An error occurred while calling export `fail` in resource `orvex-spike`:   citizen:/scripting/lua/scheduler.lua:580: boom  --- | erreur (string) |
| throw synchrone | throwSync("boom") | throw new Error | ERREUR :   An error occurred while calling export `throwSync` in resource `orvex-spike`:   nil  --- | erreur (string) |
| promesse résolue | delayed(50, "ok") | Promise | "ok" | string |
| GetInvokingResource (autre ressource) | whoami() depuis orvex-spike-probe | - | {current="orvex-spike", invoking="orvex-spike-probe"} | table (map 2 keys) |
| GetInvokingResource (même ressource) | whoamiSelf() | export appelé par orvex-spike | {current="orvex-spike", invoking="orvex-spike"} | table (map 2 keys) |
| console.log depuis un callback socket | socketLog() | voir la console | true | boolean |

### echo vs echoAsync (différences seulement)

- aucune

### Latence

Horloge : os.nanotime ; 1000 appels par ligne ; charge utile = {active=true, id=1, identifier="license:abc", money=100}

| appel | n | moy. (ms) | p95 (ms) | min (ms) | max (ms) |
|---|---|---|---|---|---|
| JS echo (synchrone) | 1000 | 0.0218 | 0.0644 | 0.0078 | 1.3654 |
| JS echoAsync (promesse) | 1000 | 0.0888 | 0.1818 | 0.0466 | 1.5698 |
| Lua luaEcho (référence) | 1000 | 0.0438 | 0.0264 | 0.0088 | 28.1192 |

<!-- orvexspike : fin du rapport S1 -->
