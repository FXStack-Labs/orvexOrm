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
