---
sidebar_position: 12
title: "Dépannage de la connexion à la base — ORM Lua FiveM"
sidebar_label: "Dépannage"
description: "Que faire quand OrvexORM ne se connecte pas : hôte introuvable, port fermé, pare-feu, chaîne de connexion refusée, mot de passe refusé, méthode d'authentification, TLS et version du serveur."
---

# Dépannage

Quand la base ne répond pas, la ressource `orvexorm` écrit une ligne dans la console, une seule fois : `waiting for the database (CODE: message)` pendant l'attente au démarrage, puis `database connection failed (CODE: message)` si les échecs continuent. Le code t'indique la section à lire ci-dessous. Tape `orvexorm status` pour voir l'état du pool.

Ces lignes ne montrent jamais la chaîne de connexion, le mot de passe ni l'hôte : compare-les avec ton `orvex_connection_string`.

## La base est injoignable

`CONNECT_FAILED` donne l'erreur système entre parenthèses, suivie d'une piste :

| Dans le message | Cause probable | Que faire |
|---|---|---|
| `ENOTFOUND` | Le nom d'hôte ne se résout pas | Vérifie l'orthographe de l'hôte ; un nom de service Docker ne se résout que dans le même réseau Docker |
| `EAI_AGAIN` | La résolution DNS a échoué ou expiré | Vérifie l'hôte, puis le DNS de la machine qui fait tourner FXServer |
| `ECONNREFUSED` | Rien n'écoute sur ce port ou ce socket | Démarre la base, vérifie le port (3306 pour MySQL et MariaDB, 5432 pour PostgreSQL) et qu'elle écoute sur l'adresse visée, pas seulement sur `127.0.0.1` ; avec un socket, vérifie `socketPath` |
| `ETIMEDOUT` | L'hôte ne répond pas | Vérifie l'hôte, puis le pare-feu des deux machines et celui de l'hébergeur |
| `EHOSTUNREACH`, `ENETUNREACH` | Aucune route vers cette adresse | Vérifie l'adresse et le réseau de la machine FXServer |
| `ENOENT` | Pas de fichier socket à ce chemin | Vérifie `socketPath` et que la base tourne |

`CONNECT_TIMEOUT` veut dire que la connexion ne s'est pas ouverte dans le délai `connectTimeout` : en général un pare-feu qui jette les paquets, ou une mauvaise adresse.

Une base dans un autre conteneur, sur le réseau local ou derrière une IP privée est distante : il lui faut TLS, voir [Docker et réseau local](./connection.md#docker-et-réseau-local).

## La chaîne de connexion est refusée

`CONFIG_INVALID` donne la position de la partie fautive et, pour une option connue, son nom. Il ne répète jamais une valeur.

Dans le mot de passe d'une URL, les caractères spéciaux s'encodent en pourcent : `%` devient `%25`, `@` `%40`, `/` `%2F` et `?` `%3F`. Les options commencent au premier `?` : un `?` non encodé coupe le mot de passe, et la suite peut être lue comme l'hôte. Quand la partie après le premier `?` contient un `@`, le refus se termine par cette piste, et une chaîne qui passe quand même reçoit l'avertissement `an unknown option holds an '@'`. Encode le `?`, puis `restart orvexorm`.

La forme clé=valeur (`user=fivem;password=...;host=...`) n'a pas ce piège pour `?`, `@` ou `/`. Voir [la chaîne de connexion](./connection.md#la-chaîne-de-connexion).

## L'identification est refusée

- `AUTH_FAILED` : l'utilisateur ou le mot de passe est faux, ou l'utilisateur n'a pas le droit de se connecter depuis cette machine (sur MySQL et MariaDB, un compte s'écrit `'user'@'host'`). Après la correction, fais `restart orvexorm` : sinon le pool attend 5 min avant de réessayer.
- `AUTH_UNSUPPORTED` : le compte utilise une méthode d'authentification qu'OrvexORM ne gère pas. Le message donne l'`ALTER USER` adapté à ton serveur : `caching_sha2_password` sur MySQL, `mysql_native_password` sur MariaDB. Sur MySQL, ne reviens pas à `mysql_native_password` : la 8.4 le désactive par défaut et la 9.0 l'a retiré. Les méthodes acceptées sont dans [Authentification](./connection.md#authentification).

## Erreurs TLS

- `TLS_REQUIRED` : l'hôte est distant et `sslmode` accepte le clair. Active TLS.
- `TLS_UNAVAILABLE` : le serveur ne propose pas TLS. Active-le sur la base.
- `TLS_CERT_INVALID` : le certificat n'est pas reconnu ou porte un autre nom. Pour un certificat auto-signé, passe en `sslmode=verify-ca` avec `sslrootcert`.

Tout est détaillé dans [TLS](./connection.md#tls).

## La version du serveur est refusée

MySQL avant la 8.0, MariaDB avant la 10.4 et PostgreSQL avant la 14 sont refusés à la connexion avec `CONNECT_FAILED`, dont le message donne la version minimale (« ... or later is required » ou « ... is not supported »). MySQL et MariaDB sont vérifiés avant l'envoi du moindre identifiant. PostgreSQL ne donne sa version qu'après la connexion : il est vérifié juste après. Mets la base à jour.

## Toujours bloqué

Tous les codes, avec leur cause, sont dans [Codes d'erreur](./errors.md). Pour l'attente du pool et les saccades une fois connecté, voir [Exploitation et incident](./connection.md#exploitation-et-incident).
