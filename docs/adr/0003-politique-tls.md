# 0003. TLS obligatoire hors connexion locale

Statut : accepté (2026-11-21)

## Contexte

Une base FiveM est souvent hébergée ailleurs que le serveur de jeu. En clair, le mot de passe (ou son dérivé) et toutes les données circulent sur le réseau. oxmysql n'active TLS que si l'option `ssl` est fournie. En local (XAMPP, socket), TLS est rarement configuré et n'apporte rien.

## Décision

- **Local** = `localhost`, `127.0.0.1`, `::1` ou socket local, après normalisation (minuscules, littéraux IP canoniques ; le point final est gardé, donc `localhost.` est distant). Toute autre forme (`localhost.`, `127.1`, `0.0.0.0`, `::ffff:127.0.0.1`, nom privé, service Docker) est distante. Pas de résolution DNS pour décider.
- En local : pas de chiffrement par défaut ; TLS reste possible s'il est demandé.
- En distant : TLS obligatoire. Si le serveur ne sait pas chiffrer → `TLS_UNAVAILABLE` ; si la configuration demande le clair (`sslmode=disable|allow|prefer`) → `TLS_REQUIRED`. Jamais de repli en clair.
- Certificat vérifié par défaut (`verify-full`). Réglages : `sslmode=verify-ca` avec `sslrootcert` (recommandé pour l'auto-signé), `sslmode=require` (chiffré sans vérification, avec un avertissement au journal). Comme libpq, `verify-ca` exige un fichier `sslrootcert` et `sslrootcert=system` n'est accepté qu'avec `verify-full` : sinon `CONFIG_INVALID`.
- Défense en profondeur : pour `localhost`, résolution limitée à la boucle locale ; après `connect`, `socket.remoteAddress` doit être une adresse de boucle locale avant tout envoi d'identifiants ; octets reçus en clair après la mise à niveau TLS → `PROTOCOL_ERROR` ; TLS ≥ 1.2.
- Authentification en clair (`mysql_clear_password`, cleartext PG) refusée par défaut ; `allowCleartextPassword=true` n'est accepté qu'avec un TLS vérifié (`verify-ca` ou `verify-full`), contrôlé au chargement de la configuration. Le chemin RSA de `caching_sha2_password` ne sert qu'en local.

## Conséquences

- Une base dans un autre conteneur, sur le LAN ou en IP privée sans TLS est refusée. Le message d'erreur et le guide expliquent comment activer TLS.
- Les tests CI « distants » visent l'IP du conteneur sur le réseau bridge, avec une CA générée dans le job.
- `require` reste vulnérable à un intermédiaire actif ; la doc pousse `verify-ca`.
- `caching_sha2_password` et `sslmode=require` (constat de J2, à confirmer par le mainteneur) : le pilote n'envoie jamais le mot de passe, même une seule fois, sur un TLS non vérifié. Or MySQL 8 demande ce mot de passe (authentification complète) à la première connexion d'un utilisateur après chaque redémarrage du serveur ou `FLUSH PRIVILEGES`, tant que son cache est vide. Un hôte distant en `require` avec un utilisateur `caching_sha2_password` (le défaut de MySQL 8) échoue donc en `AUTH_UNSUPPORTED` par intermittence : jusqu'à ce qu'un autre client remplisse le cache. Le message le dit et donne la correction durable : `sslmode=verify-ca` avec `sslrootcert`. Conséquences à reprendre :
  - J4 : au démarrage et dans le disjoncteur, cette erreur n'est pas une panne passagère du réseau ; le journal doit l'expliquer une fois, sans boucle de reconnexion ;
  - J13 : le guide TLS l'explique à côté de la recommandation `verify-ca`.
  - Amendement (revue ARGUS A-07, 2026-11-22) : ce refus dépend de l'état du serveur, pas de la configuration. Il garde le code `AUTH_UNSUPPORTED`, mais il est marqué rejouable (`retryable = true`) et le disjoncteur le traite comme un échec passager : ouverture après trois échecs, recul plafonné à 30 s au lieu de 5 min. Le pool repart seul dès qu'un autre client a rempli le cache du serveur (test `driver/tests/recovery/caching-sha2-flush.test.ts` : reprise en moins de 3 s après le remplissage sur MySQL 8.4). La règle ne change pas : jamais de mot de passe sur un TLS non vérifié.
- `verify-full` vérifie le nom d'hôte explicitement (`tls.checkServerIdentity`) après la poignée de main, avant tout identifiant : Bun saute ce contrôle sur une socket mise à niveau, Node 22 le fait déjà. Le résultat ne dépend donc pas du runtime.
