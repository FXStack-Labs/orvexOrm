# Checklist FXServer : jalon J0 et spike S1

Ce dossier sert aux vérifications manuelles sur un vrai FXServer (plan 2.0, jalon J0, spike S1). Ni la ressource `orvexorm` ni la CI Lua ne le chargent : la CI ne lance que `tests/test_*.lua`.

| Dossier | Ressource | Rôle |
|---|---|---|
| `spike-bridge/` | `orvex-spike` | Exports JS, enregistrés par `globalThis.exports` comme le bundle du pilote : `echo`, `echoAsync`, `inspect`, `make`, `describeKind`, `delayed`, `fail`, `throwSync`, `big`, `whoami`, `whoamiSelf`, `socketLog` |
| `spike-probe/` | `orvex-spike-probe` | Sonde Lua, commande console `orvexspike` |
| `j0-consumer/` | `orvex-j0-consumer` | Consommateur via `@orvexorm/lib/import.lua`, commande console `orvexj0` |
| `spec/` | — | Tests des fonctions pures de la sonde et du pont (hors serveur) |

## 1. Prérequis

- Artefact FXServer **12913 ou plus récent** : `orvex-spike` le déclare avec `dependencies { '/server:12913' }` et refuse de démarrer sur un artefact plus ancien.
- Node 22 dans l'artefact (`node_version '22'`). Au démarrage, la ligne `[orvex-spike] loaded, Node 22.x` le confirme.
- Un accès à la console du serveur (ou à la console txAdmin). Les commandes ne répondent qu'à la console.

## 2. Installation

Le nom d'une ressource FiveM est celui de son dossier. Copiez (ou liez) les dossiers sous ces noms exacts :

```bash
# depuis la racine du dépôt, RESOURCES = dossier resources du serveur
mkdir -p "$RESOURCES/[orvex-test]"
cp -r tests/fivem/spike-bridge "$RESOURCES/[orvex-test]/orvex-spike"
cp -r tests/fivem/spike-probe  "$RESOURCES/[orvex-test]/orvex-spike-probe"
cp -r tests/fivem/j0-consumer  "$RESOURCES/[orvex-test]/orvex-j0-consumer"
```

Le dossier `orvexorm` doit lui aussi s'appeler `orvexorm`.

Lignes à ajouter dans `server.cfg`, dans cet ordre :

```cfg
ensure orvexorm
ensure orvex-spike
ensure orvex-spike-probe
ensure orvex-j0-consumer
```

## 3. Critères d'acceptation J0

1. **Version** : au `ensure orvexorm`, la console affiche la version de `fxmanifest.lua` (`2.0.0-dev` pendant le développement).
   - Résultat : ☐ OK ☐ ÉCHEC, ligne affichée : `…`
2. **Consommateur** : tapez `orvexj0`. La ressource, chargée via `@orvexorm/lib/import.lua`, appelle `exports.orvexorm:ping()` dans un thread et doit afficher :

   ```text
   [orvex-j0-consumer] OrvexORM chargé via import.lua : true
   [orvex-j0-consumer] exports.orvexorm:ping() -> {ok=true, value={latencyMs=…}}
   [orvex-j0-consumer] critère J0 : OK
   ```

   - Résultat : ☐ OK ☐ ÉCHEC, lignes affichées : `…`
3. **Pas de `.js` exécuté chez le consommateur** : aucune erreur Lua du type `unexpected symbol` sur `dist/orvex-driver.js` au démarrage de `orvex-j0-consumer` (garde-fou `isLibraryScript` de `lib/import.lua`).
   - Résultat : ☐ OK ☐ ÉCHEC

## 4. Spike S1 : la matrice

Tapez `orvexspike` dans la console. La sonde tourne dans un `CreateThread` et affiche un rapport en markdown, entre `<!-- orvexspike : début du rapport S1 -->` et `<!-- orvexspike : fin du rapport S1 -->`. Copiez tout le bloc tel quel.

Le rapport contient trois parties.

**Matrice**, une ligne par cas, colonnes `cas | envoyé | vu côté JS | reçu | type Lua` :

- `envoyé` : la valeur écrite côté Lua (ou l'appel fait) ;
- `vu côté JS` : la description de la valeur reçue par JS (`inspect`), ou de la valeur construite par JS (`describeKind`) ;
- `reçu` : la valeur revenue côté Lua, décrite exactement (entiers en entier, flottants sur 17 chiffres, `-0.0`, `nan`, `inf`, chaînes non imprimables en hexadécimal, `meta` si la table a une métatable) ;
- `type Lua` : `integer`, `float`, `string`, `table (empty)`, `table (array n)`, `table (map n keys)`, ou `erreur (type)`.

Cas couverts :

- depuis Lua : `{}` vide, table à trous `{1, nil, 3}` et `{[1]=1, [3]=3}`, `nil` en fin de table, table mixte, map à clés `"1"`, `"2"`, `math.maxinteger`, `math.mininteger`, 2^53+1 (entier), 2^53 (flottant), `-0.0`, `NaN`, `inf`, `-inf`, chaîne non UTF-8, chaîne avec `\0`, UTF-8 valide, `ORM.NULL` (table vide à métatable), booléen, table imbriquée ;
- depuis JS : `Date`, `BigInt` (petit et 2^63-1), `Buffer`, `Uint8Array`, `undefined`, `null`, tableaux avec `undefined`, `null` ou un trou, objet avec `undefined`, `-0`, `NaN`, `Infinity`, 2^53+2, `0.1`, `1.0`, surrogate isolé, `Map`, `[]`, `{}` ;
- comportements : 50 000 lignes (durée et mémoire Lua), promesse rejetée, `throw` synchrone, promesse résolue, `GetInvokingResource()` depuis une autre ressource (`whoami`) et depuis la ressource elle-même (`whoamiSelf`), `console.log` depuis un callback socket.

**echo vs echoAsync** : les cas Lua dont la valeur diffère quand elle revient par une promesse résolue plutôt que par un retour synchrone. `- aucune` si tout est identique.

**Latence** : 1 000 appels pour chaque export (`echo` synchrone, `echoAsync` par promesse, et `luaEcho`, un export Lua de la sonde qui sert de référence), avec moyenne, p95, min et max en millisecondes. La ligne `Horloge` indique la source : `os.nanotime` attendu sur FXServer ; si elle affiche `os.clock`, les temps sont des temps CPU et ne valent pas grand-chose.

Pendant le rapport, la console doit aussi afficher `[orvex-spike] console.log from a socket callback: pong`. Notez si cette ligne apparaît.

## 5. Spike S1 : tests manuels

### 5.1 Redémarrage pendant une attente

1. Tapez `orvexspike pending`. La sonde appelle `delayed(10000)` et l'affiche.
2. Dans les 10 secondes, tapez `restart orvex-spike`.
3. Notez dans l'ordre les lignes affichées :
   - `[orvex-spike] onResourceStop: N pending promise(s), awaiting 500 ms` ;
   - `[orvex-spike] onResourceStop: await finished …` (présente ou absente : le handler `async` va-t-il jusqu'au bout ?) ;
   - `[orvex-spike-probe] onResourceStop observé pour …` : la sonde, qui dépend de `orvex-spike`, est-elle arrêtée avec elle ?
   - `[orvex-spike-probe] delayed rendu après … ms` : le thread reprend-il, avec une erreur ou une valeur, ou reste-t-il bloqué pour toujours ?
4. Si la sonde a été arrêtée, relancez-la : `ensure orvex-spike-probe`.

### 5.2 Arrêt simple

Tapez `restart orvex-spike` sans attente en cours et notez si la ligne `await finished` apparaît.

### 5.3 Limites du spike

- « `GetInvokingResource()` depuis `orvexorm` » et « `restart orvexorm` pendant un `Citizen.Await` » sont approchés ici avec `orvex-spike` (`whoamiSelf` et le test 5.1). Il faudra les refaire sur `orvexorm` dès que le pilote expose ses premiers exports.
- La latence compare le pont JS à un export Lua équivalent dans les mêmes conditions. Le critère J0 est relatif : le pont ne doit pas être plus lent qu'un export `echo` équivalent.

## 6. Ce qu'il faut renvoyer

1. La version exacte de l'artefact (`version` dans la console) et l'OS (Windows ou Linux).
2. Le bloc complet entre les deux commentaires `orvexspike`, sans retouche.
3. Les lignes notées aux tests 5.1 et 5.2, dans l'ordre d'affichage.
4. Le résultat des trois critères J0 (section 3), avec les lignes affichées.
5. Toute erreur ou tout avertissement de la console au démarrage des quatre ressources.

Ces résultats servent à écrire `driver/src/fivem/params.ts` et les conversions du pilote (plan 2.0, §2.4 et §3.4) : chaque cas surprenant doit y apparaître.

## 7. Tests hors serveur

Les fonctions pures de la sonde et du pont se testent sans FXServer :

```bash
# Lua (description des valeurs, tableau markdown, statistiques, matrice)
docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/fivem/spec/report_spec.lua

# JS (description des valeurs, valeurs JS, lignes, délais)
bun test tests/fivem/spec

# Biome, avec la configuration de ce dossier
cd tests/fivem && ../../driver/node_modules/.bin/biome check .
```
