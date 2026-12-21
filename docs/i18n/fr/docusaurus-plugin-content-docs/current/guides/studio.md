---
sidebar_position: 11
title: "Studio — interface web de base de données pour FiveM"
sidebar_label: "OrvexORM Studio"
description: "Lance OrvexORM Studio sur ton serveur FiveM pour parcourir et modifier ta base MySQL, MariaDB ou PostgreSQL dans le navigateur : token, tunnel SSH, liste d'accès et protections."
---

# OrvexORM Studio

OrvexORM Studio est une **interface web** pour consulter et modifier ta base de données depuis ton navigateur. L'idée est celle de Prisma Studio, adaptée à FiveM.

## Lancement

Rien à installer : le Studio est écrit entièrement en Lua et intégré à la ressource orvexorm. Il fonctionne sur **MySQL**, **MariaDB** et **PostgreSQL** : ses requêtes passent par l'adaptateur par défaut de l'ORM et son dialecte, comme celles des modèles.

### Depuis la console txAdmin

Tape dans la console :

```
orvexstudio
```

Le Studio :
1. Génère un **token secret** avec la source aléatoire du système, ou utilise le convar `orvex_studio_token` s'il est défini (il doit être assez fort, sinon le Studio refuse de démarrer : voir [Token fixe](#token-fixe--orvex_studio_token))
2. Active les routes web intégrées à la ressource
3. Affiche l'URL d'accès dans la console

```
══════════════════════════════════════════════════
  OrvexORM Studio
══════════════════════════════════════════════════

  URL : http://localhost:30120/orvexorm/?token=a1b2c3d4e5f6...
  This URL holds the token: console output may be mirrored to txAdmin and log files, stop the Studio when done.

  Allowed addresses : 127.0.0.1, ::1 (convar orvex_studio_allow)

  The allowlist and the lockout use the TCP peer address (req.address).
  Behind a reverse proxy on the same host every client looks like 127.0.0.1:
  the loopback default then admits everyone the proxy serves.

  Share this URL only with trusted people.
  Traffic is plain HTTP: from a remote machine, use an SSH tunnel
  (ssh -L 30120:127.0.0.1:30120 user@server) instead of widening the allowlist.
  Stop the Studio as soon as you are done.
  Type 'orvexstudio stop' to stop.
  This Studio session expires after 30 minutes.

══════════════════════════════════════════════════
```

L'URL contient le token : la console peut être recopiée dans txAdmin ou dans des fichiers de log, d'où l'avertissement juste en dessous. Arrête le Studio dès que tu as fini, et ne colle pas la console complète dans un ticket ou un canal public pendant qu'il tourne.

Pour arrêter :
```
orvexstudio stop
```

### Accès à distance : tunnel SSH (recommandé)

Par défaut, le Studio ne répond **qu'aux connexions locales** (`127.0.0.1` et `::1`). Si ton serveur est distant, ne l'ouvre pas au réseau : crée un tunnel SSH depuis ton PC, qui fait passer ta connexion pour une connexion locale.

```bash
# Sur ton PC
ssh -L 30120:127.0.0.1:30120 user@ton-serveur
```

Laisse ce terminal ouvert, puis ouvre dans ton navigateur l'URL affichée dans la console, telle quelle :

```
http://localhost:30120/orvexorm/?token=a1b2c3d4...
```

Le port `30120` est le port HTTP de FiveM par défaut (le même que ton serveur). Si ton serveur écoute sur un autre port (`netPort`, fixé par le premier `endpoint_add_tcp`), le bandeau affiche ce port dans l'URL et dans la commande du tunnel : utilise-le des deux côtés (`-L <port>:127.0.0.1:<port>`).

### Autoriser d'autres adresses : `orvex_studio_allow`

Le convar `orvex_studio_allow` liste les adresses autorisées. Il est lu **au lancement de `orvexstudio`** : modifie-le avant de lancer le Studio (ou fais `orvexstudio stop` puis `orvexstudio`).

```cfg title="server.cfg (ou console)"
# Défaut : loopback uniquement
set orvex_studio_allow "127.0.0.1, ::1"

# Ajouter un poste du réseau local et une plage IPv4
set orvex_studio_allow "127.0.0.1, ::1, 192.168.1.20, 10.0.0.0/24"

# N'importe quelle adresse (déconseillé)
set orvex_studio_allow "*"
```

| Entrée | Exemple | Effet |
|---|---|---|
| Adresse IPv4 ou IPv6 exacte | `192.168.1.20`, `::1` | Autorise cette adresse |
| Plage IPv4 CIDR | `10.0.0.0/24` | Autorise toute la plage |
| `*` | `*` | Autorise toutes les adresses |

Les entrées sont séparées par des virgules ou des espaces. Une entrée invalide est ignorée (un message s'affiche dans la console) ; si aucune entrée n'est valide, **personne** n'est autorisé. Une valeur vide revient au défaut.

:::danger[Le trafic est en HTTP clair]
Le Studio n'a pas de HTTPS : en élargissant la liste, le token et le contenu de ta base passent **en clair** sur le réseau. Préfère toujours le tunnel SSH.
:::

:::caution[Derrière un proxy (txAdmin, reverse proxy)]
La liste d'autorisation, la limite de requêtes et le verrouillage anti-bruteforce utilisent l'adresse **TCP du pair** (`req.address`), pas un en-tête comme `X-Forwarded-For`. Derrière un proxy, c'est l'adresse **du proxy**, pour tous les clients. Avec un reverse proxy sur la **même machine**, tout le monde arrive donc en `127.0.0.1` : la liste par défaut (loopback) laisse passer **tous** les clients que le proxy sert, et un seul verrouillage bloque tout le monde. N'expose jamais le chemin `/orvexorm/` du Studio par un proxy public, et n'autorise jamais l'adresse d'un proxy exposé sur internet.
:::

### Accès par un nom d'hôte : `orvex_studio_host`

Le Studio vérifie aussi l'en-tête `Host` de chaque requête. Il accepte `localhost`, une adresse IP (`127.0.0.1`, `192.168.1.20`, `[::1]`) avec n'importe quel port, et les noms listés dans le convar `orvex_studio_host`. Tout autre nom reçoit un simple `404 Not Found`, sans log ni comptage : une page web qui fait pointer son propre nom de domaine vers ton serveur (DNS rebinding) ne peut pas parler au Studio. Si tu ouvres le Studio par un nom (une entrée de `/etc/hosts`, un nom du réseau local), ajoute-le :

```cfg title="server.cfg"
set orvex_studio_host "monserveur.lan, dev.local"
```

Les noms sont séparés par des virgules ou des espaces, sans port. Comme `orvex_studio_allow`, le convar est lu au lancement de `orvexstudio`.

## Sécurité

Le Studio est protégé par un **token aléatoire** généré à chaque lancement avec `/dev/urandom`. Si cette source n'est pas disponible (serveur **Windows**), le Studio ne génère pas de token prévisible : il refuse de démarrer tant que `orvex_studio_token` n'est pas défini.

### Token fixe : `orvex_studio_token`

Tu peux fournir ton propre token (c'est obligatoire sur Windows). Pour en générer un :

```bash
openssl rand -hex 32
```

```cfg title="server.cfg"
set orvex_studio_token "colle-ici-les-64-caracteres-generes"
```

Le token est **vérifié** au lancement : il faut au moins 32 caractères, au moins 10 caractères différents et environ 128 bits d'entropie (longueur × log2 du nombre de caractères différents). Un token trop court ou trop répétitif (`aaaa...`, `12341234...`, un motif répété comme `0123456789` quatre fois, un mot de passe) fait refuser le démarrage, avec ce message dans la console :

```
orvex_studio_token is too weak: use at least 32 random characters (128 bits or more). Generate one with: openssl rand -hex 32
```

`openssl rand -hex 32` (64 caractères hexadécimaux) et `openssl rand -base64 32` passent largement. Ce contrôle reste une heuristique : il écarte les tokens manifestement faibles, il ne mesure pas l'entropie réelle d'un token choisi à la main. Si ton token actuel est refusé après une mise à jour, régénère-le avec `openssl rand -hex 32`.

:::info[Hôte sans `/dev/urandom` (Windows)]
Le nonce CSP de la page, qui ne protège que contre l'injection de script, est alors rempli par le générateur sécurisé du pilote embarqué (`node:crypto`), solide sur Windows aussi. Ce n'est que si cette source du pilote est injoignable que le nonce retombe sur `math.random` (initialisé avec l'horloge et le token), et la console affiche alors un avertissement. Le token, lui, ne retombe jamais sur cette source : il vient de `orvex_studio_token`.
:::

### Protections

- **Filtrage réseau** : une requête venant d'une adresse hors de `orvex_studio_allow`, dont l'en-tête `Host` n'est pas accepté (voir [`orvex_studio_host`](#accès-par-un-nom-dhôte--orvex_studio_host)) ou que le navigateur marque `Sec-Fetch-Site: cross-site` reçoit un simple `404 Not Found`, sans log, avant tout comptage
- Studio arrêté : toute requête reçoit le même `404 Not Found` (pas de log, rien ne trahit sa présence)
- Le token dans l'URL (`?token=`) n'est accepté **que pour le premier chargement de la page**. La page le retire de la barre d'adresse, le garde en mémoire et l'envoie ensuite dans l'en-tête `X-Studio-Token`. Les routes `/api/*` refusent le token en paramètre d'URL (`403`)
- Recharger la page après le retrait du token donne un `403` : rouvre l'URL affichée dans la console
- Aucun cookie d'authentification n'est créé
- Le token expire après **30 minutes** ; relance `orvexstudio` pour obtenir une nouvelle session (nouveau token, nouvelle URL), sans passer par `orvexstudio stop`. Les verrouillages et les compteurs de l'ancienne session sont effacés. Tant que la session n'a pas expiré, `orvexstudio` répond « Already running »
- Sans token valide, la requête est refusée avec un `403`
- **Protection anti-bruteforce** : une IP est verrouillée pendant **5 minutes** après **5 tokens invalides** envoyés dans l'en-tête `X-Studio-Token`. Pendant le verrouillage, toute requête de cette adresse reçoit un `429`, token valide compris : un essai juste ne se distingue pas d'un faux. Un mauvais token en paramètre d'URL (`/?token=...`) reçoit un `403` et ne compte pas pour le verrouillage : une page web tierce ne peut donc pas verrouiller ton adresse (ni l'entrée du tunnel SSH) en multipliant les liens. Au-delà de **20 mauvais tokens d'URL par minute**, tout token en paramètre d'URL, même valide, reçoit un `429` jusqu'à la fin de la minute ; le token envoyé dans l'en-tête n'est pas concerné. Chaque `429` (verrouillage, limite de requêtes, limite des tokens d'URL) porte un en-tête `Retry-After` avec le nombre de secondes restant avant la fin du verrouillage ou de la fenêtre
- Les autres ressources du serveur ne sont pas filtrées : elles ont déjà accès à la base, et une requête envoyée avec `PerformHttpRequest` arrive depuis l'adresse locale. Une ressource malveillante peut donc verrouiller le loopback. Relancer `orvexstudio` (après `orvexstudio stop`) efface les verrouillages ; n'installe que des ressources de confiance
- Les requêtes sans token valide sont limitées à **120 par minute et par adresse** : une page qui multiplie les requêtes ne bloque pas celles qui portent le bon token. Les corps sont limités à **1 Mio** et ne sont lus qu'après la vérification du token. Une requête illisible garde le code `VALIDATION_ERROR`, avec un statut et une `reason` précis : un corps de plus de 1 Mio reçoit `413` (`BODY_TOO_LARGE`), un JSON malformé `400` (`MALFORMED_JSON`), un chemin de plus de 2048 caractères `414` (`URI_TOO_LONG`). Un champ invalide reçoit toujours `422`
- La page ne répond qu'à `GET` et `HEAD`. Une autre méthode, ou une méthode non prévue sur une route `/api/*`, reçoit un `405` avec l'en-tête `Allow`
- Une écriture (ajout, modification, suppression) n'accepte que des valeurs **chaîne, nombre, booléen ou `null`** pour les colonnes et la clé primaire : un objet ou un tableau JSON reçoit un `422`
- **Clé primaire vérifiée par le serveur** : une modification ou une suppression doit nommer exactement la clé primaire de la table, lue dans `information_schema`. Une clé partielle (une seule colonne d'une clé composée), une colonne hors de la clé, une table sans clé primaire ou une clé primaire binaire reçoivent un `422`. Les colonnes écrites, filtrées ou triées doivent exister dans la table, et toutes les routes d'une table (comptage compris) ne servent que les tables de base que liste l'introspection : une vue ou une table du catalogue (`pg_stat_activity`…) reçoit un `404`. Sur PostgreSQL, le nom de la table est qualifié par le schéma lu (`"public"."users"`), pour que `search_path` ne le résolve pas vers `pg_catalog` ou une table temporaire
- **Une ligne au plus par écriture** : `LIMIT 1` sur MySQL et MariaDB ; sur PostgreSQL, qui n'a pas de `LIMIT` dans `UPDATE` et `DELETE`, l'écriture passe par une [transaction interactive](/docs/guides/transactions) annulée si elle touche plus d'une ligne (`409`). Cette transaction occupe une connexion du pool, celui du serveur de jeu : le Studio n'en ouvre qu'**une à la fois** (une deuxième écriture simultanée reçoit `503` avec `reason = STUDIO_WRITE_BUSY`), la requête attend un verrou 5 secondes au plus (`504`) et la transaction dure 10 secondes au plus. Il faut au moins 3 connexions dans le pool (`poolSize`), sinon l'écriture reçoit `503` (`reason = POOL_BUSY`)
- **Erreurs de la base** : le navigateur reçoit un code (`CONFLICT`, `VALIDATION_ERROR`, `TIMEOUT`…), un message générique et le code stable du pilote dans `reason` (`UNIQUE_VIOLATION`, `INVALID_VALUE`…), jamais le texte du serveur ni une valeur. Le journal du serveur garde le code et le message du pilote, sans valeur. Si la connexion tombe pendant le `COMMIT` d'une écriture PostgreSQL, personne ne sait si elle a été appliquée : le Studio répond `409` avec `reason = COMMIT_UNKNOWN`, sans proposer de réessayer, et demande de recharger la table pour vérifier
- Les refus pour limite de requêtes ou verrouillage sont journalisés **une fois** par fenêtre ou par verrouillage, pas à chaque requête
- La page est servie avec une politique CSP stricte (scripts et styles limités à un nonce par chargement) et les données des lignes sont toujours insérées comme du texte : une valeur stockée par un joueur ne peut pas exécuter de script dans ton navigateur. Les réponses JSON et les `404` portent `Content-Security-Policy: default-src 'none'`, et toutes les réponses `Cross-Origin-Resource-Policy: same-origin`, `Cross-Origin-Opener-Policy: same-origin` et `Permissions-Policy: camera=(), microphone=(), geolocation=()`

:::caution
OrvexORM Studio est un **outil de développement**. Tant qu'il tourne, quiconque a le token **et** une adresse autorisée a un accès complet à ta base de données. Le token est régénéré à chaque démarrage, mais prends l'habitude d'arrêter le Studio (`orvexstudio stop`) dès que tu as fini.
:::

## Fonctionnalités

### Voir toutes les tables

Le panneau de gauche liste les tables du schéma courant (la base de la chaîne de connexion sur MySQL, `current_schema()` sur PostgreSQL), avec leur nombre de lignes. Chaque nombre est lu une fois, au chargement de la page, puis de nouveau seulement quand tu ouvres la table ou que tu y ajoutes ou supprimes une ligne depuis le Studio : les autres peuvent dater jusqu'au prochain rechargement de la page. Les vues n'y figurent pas. Clique sur une table pour afficher son contenu.

### Parcourir les données

- **Pagination** : navigue page par page (10, 25, 50 ou 100 lignes par page)
- **Tri** : clique sur un en-tête de colonne pour trier (ASC/DESC)
- **Filtres** : filtre les données par colonne avec les opérateurs `=`, `!=`, `>`, `<`, `LIKE`, `IS NULL`, etc. `LIKE` cherche le texte tel quel (`%` et `_` comptent comme des caractères) **sans tenir compte de la casse**, sur les trois bases. `=` et `!=` sur une colonne texte (`VARCHAR`, `CHAR`, `TEXT`) ignorent aussi la casse, comme les collations de MySQL (`LOWER()` sur PostgreSQL). Une colonne `uuid` de PostgreSQL se compare telle quelle (le type ignore déjà la casse). Une colonne JSON ne se trie pas et ne se filtre qu'avec `LIKE`, `IS NULL` et `IS NOT NULL` (le `json` de PostgreSQL n'a ni égalité ni ordre)
- **Dates** : affichées et saisies en `AAAA-MM-JJ HH:MM:SS`, à l'heure locale du serveur (le fuseau par défaut du pilote). Les millisecondes d'une colonne `DATETIME(3)` ou `timestamp(3)` sont affichées et gardées à l'édition
- **Binaire** : une colonne `BLOB` ou `bytea` s'affiche `[binary, N bytes]`, ne se modifie pas, ne se trie pas et ne se filtre qu'avec `IS NULL` et `IS NOT NULL` : des filtres répétés sur sa valeur permettraient de la lire octet par octet. Une table dont la clé primaire est binaire s'affiche, mais ses lignes ne se modifient ni ne se suppriment dans le Studio
- **Colonnes générées** (`GENERATED ALWAYS AS … STORED`, `VIRTUAL`) : en lecture seule, sur les trois bases ; le serveur refuse de les écrire (`422`)

### Modifier les données

- **Ajouter une ligne** : clique sur « Add Row », remplis le formulaire et valide
- **Modifier une ligne** : utilise le bouton d'édition de la ligne pour ouvrir l'éditeur
- **Supprimer une ligne** : clique sur le bouton de suppression (avec confirmation)

L'éditeur n'envoie que les colonnes que tu as **modifiées** (y compris une colonne qui passe à `NULL` ou qui en sort). Une colonne que le serveur de jeu change pendant que l'éditeur est ouvert n'est donc plus écrasée par l'ancienne valeur. Si rien n'a changé, aucune requête ne part et le message « No changes to save » s'affiche. Il n'y a pas de verrou : si deux personnes modifient la même colonne, la dernière écriture l'emporte.

Si la ligne n'existe plus (supprimée entre-temps par le jeu ou par quelqu'un d'autre), la modification ou la suppression reçoit un `404` avec le code `NOT_FOUND` : le Studio affiche l'erreur, ferme l'éditeur et recharge la grille. Une modification qui ne change aucune valeur d'une ligne existante réussit toujours, avec `affectedRows = 1` : le pilote compte les lignes trouvées. Un ajout renvoie l'id généré (`RETURNING` sur PostgreSQL).

Les champs du formulaire s'adaptent automatiquement au type de la colonne :

| Type MySQL / MariaDB | Type PostgreSQL | Champ |
|---|---|---|
| VARCHAR, CHAR | `character varying`, `uuid` | Champ texte |
| TEXT, JSON, SET | `text`, `json`, `jsonb` | Zone de texte |
| INT, BIGINT, FLOAT, DOUBLE, DECIMAL | `integer`, `bigint`, `real`, `double precision`, `numeric` | Champ nombre |
| TINYINT(1), BIT(1) | `boolean` | Case à cocher ; champ nombre si la valeur n'est pas 0, 1, `true`, `false` ou `NULL` (par exemple 3 ou -1), pour ne pas la réécrire à 0 |
| DATE | `date` | Sélecteur de date |
| DATETIME, TIMESTAMP | `timestamp`, `timestamptz` | Sélecteur date + heure |
| ENUM | — | Liste déroulante (valeurs lues dans le type de la colonne) |
| BLOB, BINARY | `bytea` | Lecture seule |

Sur PostgreSQL, une colonne déclarée `ENUM` par une migration OrvexORM est un `VARCHAR` avec une contrainte `CHECK` : elle s'édite dans un champ texte, et une valeur hors de la liste reçoit `422`.

### Voir le schéma

L'onglet « Schema » affiche la structure de la table (colonnes, types, clés, valeurs par défaut), lue par la même introspection qu'[`ORM.introspect`](/docs/api/orm) : même forme sur les trois bases.

### Journal des requêtes

« Query log », en haut du panneau de gauche, liste les dernières requêtes passées par le pilote pendant que le Studio tourne, de la plus récente à la plus ancienne : heure, ressource qui a envoyé la requête, durée (attente du pool comprise), lignes renvoyées (ou lignes trouvées pour une écriture, ou code d'erreur en cas d'échec) et SQL. Un lot ajoute une ligne par requête : chacune affiche le temps de sa requête, et la première compte aussi l'attente du pool. Si le lot échoue, la ligne de la requête en échec couvre tout le lot jusqu'à l'erreur. Un lot qui échoue sans requête en cause (pool plein, base injoignable, options invalides, `COMMIT` en échec) n'a qu'une ligne, `batch of N statements`. Tu peux filtrer par ressource, chercher dans le SQL et trier par durée. « Refresh » recharge la liste.

- Le pilote garde les **500 dernières requêtes** en mémoire, et seulement pendant une session du Studio : `orvexstudio` démarre le journal, `orvexstudio stop` ou l'expiration du token l'efface. Le pilote le coupe de lui-même au bout de 30 minutes, même si personne n'arrête le Studio. Rien n'est écrit sur le disque
- Le SQL s'affiche avec ses `?`, **jamais les valeurs des paramètres**. Le pilote garde en mémoire les **2048 premiers caractères** de chaque requête, espaces regroupés. Quand il sert le journal, le Studio masque les mots de passe écrits en dur dans le SQL (`IDENTIFIED BY '...'`, `PASSWORD '...'`), puis coupe le texte à **300 caractères**. Une valeur écrite directement dans le SQL au lieu d'un paramètre lié, elle, apparaît : raison de plus pour toujours lier les valeurs
- Le journal couvre les requêtes simples, celles d'un lot (une ligne chacune) et celles des transactions interactives, quelle que soit la ressource, Studio compris (ressource `orvexorm`)
- Les requêtes qui atteignent [`orvex_slow_query_ms`](/docs/guides/connection) sont surlignées et marquées « slow ». Sans cette convar, rien n'est surligné
- Le journal est servi sur `GET /api/queries`, derrière le même token et la même liste d'adresses que le reste du Studio. Seule la ressource `orvexorm` peut le démarrer, l'arrêter ou le lire dans le pilote : une autre ressource qui appelle l'export `queryLog` reçoit `PERMISSION_DENIED`
- Avec un pilote perso qui ne tient pas de journal, la page reste vide et le dit

## Raccourcis clavier

| Raccourci | Action |
|---|---|
| `Escape` | Fermer la modale |

## Personnaliser `studio.html`

La page est servie avec une politique CSP sans `'unsafe-inline'`. Si tu modifies `studio.html` :

- n'ajoute pas d'attributs `onclick` / `style` inline : ils seraient bloqués ;
- garde le placeholder `{{NONCE}}` sur les balises `<script>` et `<style>` (`<script nonce="{{NONCE}}">`), remplacé à chaque chargement par un nonce aléatoire ;
- n'insère jamais une valeur de ligne avec `innerHTML` : utilise `textContent` ou `.value`.

Depuis la 2.0, `GET /api/tables/:table/schema` renvoie `{ schema, primaryKey }`. Chaque colonne a les champs `name`, `rawType`, `type` (type logique : `string`, `integer`, `boolean`, `datetime`…), `nullable`, `default`, `defaultIsExpression`, `primary`, `autoIncrement`, `generated` et `enumValues`, au lieu des champs de `DESCRIBE` (`Field`, `Type`, `Null`, `Key`, `Default`, `Extra`). Une erreur porte `error.code`, `error.message` et, pour une erreur de la base, `error.reason`.
