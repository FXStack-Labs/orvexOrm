# 0001. Pilote de connexion TypeScript écrit par nous, sans oxmysql ni mysql-async

Statut : accepté (2026-11-21)

## Contexte

OrvexORM 1.x délègue toute la connexion à oxmysql ou à mysql-async, détectés par un AutoDriver (`database/mysql.lua`). Le Lua serveur de FiveM n'a aucune API socket : une connexion directe depuis Lua est impossible. Le runtime JS serveur est Node 22, avec `net`, `tls` et `dns` non restreints. Dépendre d'oxmysql limite l'ORM : MySQL seulement, pas de transaction interactive, erreurs sans code, protocole texte avec échappement côté client, et un comportement qui suit les choix d'une autre ressource. oxmysql est sous LGPL-3.0, OrvexORM sous MIT.

## Décision

- OrvexORM 2.0 supprime le support d'oxmysql et de mysql-async, sans période de transition.
- Un pilote propre, en TypeScript, vit dans la ressource `orvexorm` (`driver/`, construit en `dist/orvex-driver.js`). Il implémente lui-même les protocoles MySQL/MariaDB et PostgreSQL : pas de mysql2 ni de node-postgres à l'exécution, aucune dépendance npm dans le bundle.
- La cryptographie passe uniquement par `node:crypto` (SHA-1, SHA-256, HMAC, PBKDF2 asynchrone, RSA OAEP, `timingSafeEqual`). Aucune primitive écrite à la main ; un plugin qui en exigerait une (`client_ed25519`, `parsec`) est reporté.
- Le code d'oxmysql n'est jamais copié. Les modules sont écrits depuis la documentation officielle des protocoles.
- Surface de protocole minimale : capabilities listées dans le plan (§3.2), jamais `MULTI_STATEMENTS`, `LOCAL_FILES`, `QUERY_ATTRIBUTES` ; PostgreSQL en protocole étendu uniquement, instruction sans nom.
- Les consommateurs atteignent le pilote par les exports de `orvexorm`, via `database/driver.lua`.
- FXServer ≥ 12913 et Node 22 sont exigés (`node_version '22'`, `dependencies { '/server:12913' }`). Les serveurs plus anciens restent sur la 1.x.

## Conséquences

- Plus de contrôle : transactions interactives, erreurs typées, durée des requêtes, TLS imposé, PostgreSQL.
- OrvexORM porte désormais la maintenance de deux protocoles réseau, de leur sécurité et de leur performance face à oxmysql. C'est l'essentiel des 95 à 135 jours estimés.
- Les serveurs qui gardent oxmysql pour leur framework ont deux pools : il faut surveiller `max_connections`.
- Le pilote partage l'event loop de tous les scripts Node : décodage incrémental, plafonds de résultat, pbkdf2 asynchrone, arrêt synchrone.
- Tests contre de vrais serveurs (6 images) et un shim FiveM sous Node 22 ; FXServer reste testé à la main.
