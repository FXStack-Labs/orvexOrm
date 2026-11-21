# 0006. Transactions interactives sur connexion épinglée

Statut : accepté (2026-11-21)

## Contexte

`ORM.transaction` ne gère qu'un lot de requêtes connues d'avance, avec le retour `(success, partiallyCommitted, cause)`. On ne peut pas lire une valeur, décider, puis écrire dans la même transaction (G1), ni verrouiller une ligne (`SELECT … FOR UPDATE`, G2). Le pool appartient à la ressource `orvexorm`, alors que les transactions sont ouvertes par d'autres ressources.

## Décision

- Le mode lot `ORM.transaction` et son contrat de retour ne changent pas. Il passe par l'export `batch`, toujours atomique (`partiallyCommitted` vaut toujours `false`).
- Nouveau mode interactif : exports `begin`, `sessionQuery`, `commit`, `rollback` ; côté Lua une API dédiée (nom proposé : `ORM.interactive(fn, opts)`).
- Une session épingle une connexion retirée du pool. Identifiant `crypto.randomUUID()`. Propriétaire = `GetInvokingResource()` (ou `orvexorm`) lu à l'entrée ; appel d'une autre ressource → `SESSION_FOREIGN`.
- Timeout dur : `orvex_transaction_timeout`, 30 s par défaut, plafond 300 s. À l'échéance : annulation de la requête en vol, ROLLBACK, réponse `SESSION_EXPIRED` ensuite (pierre tombale bornée).
- Une seule requête en vol par session (`SESSION_BUSY`). Après une erreur, la session est avortée sur les trois bases (`TX_ABORTED`), seul `rollback` est accepté. `rollback` est idempotent.
- Plafonds : sessions ≤ `poolSize - 2` au total et quota par ressource (2 par défaut).
- Arrêt d'une ressource consommatrice : ROLLBACK de ses sessions. Arrêt de `orvexorm` : destruction synchrone des sockets (le serveur annule).
- Perte de connexion pendant `COMMIT` → `COMMIT_UNKNOWN`, levé côté Lua. Après une session avortée sur MySQL : `COM_RESET_CONNECTION` et vidage du cache de requêtes préparées.
- Le cache Lua est invalidé après le commit, pour les tables écrites.

## Conséquences

- Lire-décider-écrire et verrous de ligne possibles, avec un comportement identique sur MySQL et PG.
- Une ressource mal écrite ne peut pas épuiser le pool ni toucher la session d'une autre.
- Pas de savepoints en 2.0 : on ne continue pas une session après une erreur.
