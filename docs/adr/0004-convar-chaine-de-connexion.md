# 0004. Réglage par une chaîne de connexion en convar

Statut : accepté (2026-11-21)

## Contexte

Les serveurs FiveM règlent déjà leur base avec `mysql_connection_string` (lue par oxmysql et mysql-async), en URL ou en forme clé=valeur. OrvexORM doit désormais choisir aussi la base (MySQL, MariaDB, PostgreSQL).

## Décision

- Convar `orvex_connection_string`, repli sur `mysql_connection_string`. Si les deux sont vides : `CONFIG_MISSING` au démarrage et sur chaque appel.
- Formats acceptés : URL `mysql://`, `mariadb://`, `postgres://`, `postgresql://` (identifiants en encodage pourcent, IPv6 entre crochets, socket via `?socketPath=` ou `host=/…`) et forme clé=valeur d'oxmysql avec ses alias (`server`, `uid`, `pwd`, `db`…), qui vaut MySQL.
- Le schéma choisit le dialecte. La variante MySQL ou MariaDB vient du handshake ; un schéma qui ne correspond pas donne un avertissement, pas une erreur.
  - État au 2026-12-08 : l'avertissement n'existe pas. `mariadb://` est un simple alias de `mysql://` (`driver/src/config/connection-string.ts`), le schéma ne sert qu'à choisir le dialecte, et la variante MySQL ou MariaDB vient seule du handshake. Un schéma `mysql://` ou `mariadb://` croisé fonctionne donc sans erreur ni avertissement, comme le disent le plan et le guide de connexion. Ajouter l'avertissement reste une décision du mainteneur.
- Options de requête : `sslmode`, `sslrootcert`, `ssl` (alias), `timezone`, `poolSize`, timeouts ; options d'oxmysql inconnues ignorées avec un avertissement.
- Isolation : `orvex_transaction_isolation_level`, repli `mysql_transaction_isolation_level`.
- Les messages d'erreur donnent la position et la clé, jamais la valeur. Le mot de passe n'est jamais journalisé ni renvoyé par `info()` ; `Logger.sanitize` masque tout `scheme://user:pass@`.
- La doc impose `set` (jamais `setr` ni `sets`, qui publient la valeur).

## Conséquences

- Migration sans effort pour qui a déjà `mysql_connection_string`.
- Changer la convar demande `restart orvexorm` ; le Lua détecte une divergence de dialecte à `ORM.ready()`.
- Les options d'URL qui changeaient le comportement (`multipleStatements`) n'ont plus d'effet : SQL brut à plusieurs requêtes cassé, documenté.
