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
- Plafonds : sessions ≤ `poolSize - 2` au total et quota par ressource (2 par défaut). Un `begin` qui attend sur le quota de sa propre ressource ne retient jamais celui d'une autre ressource ; une ressource a au plus `maxWaiting` `begin` en attente (au-delà, `POOL_BUSY`). Le `COMMIT` et le `ROLLBACK` d'une session reçoivent au plus le temps qui lui reste plus 5 s de grâce (revue J10).
- Arrêt d'une ressource consommatrice : ROLLBACK de ses sessions. Arrêt de `orvexorm` : destruction synchrone des sockets (le serveur annule). Seul l'`onResourceStop` déclenché par FXServer compte (aucune ressource appelante) : n'importe quelle ressource peut déclencher cet événement local avec `TriggerEvent` (revue J10).
- Perte de connexion pendant `COMMIT` → `COMMIT_UNKNOWN`, levé côté Lua. Après une session avortée sur MySQL : `COM_RESET_CONNECTION` et vidage du cache de requêtes préparées.
  > **Écart en attente de validation (plan 2.0, J10, écart 1).** L'implémentation envoie `ROLLBACK` puis rend la connexion au pool, ou la détruit si une instruction a modifié la session ou si le `ROLLBACK` échoue ; elle n'envoie pas `COM_RESET_CONNECTION`. Ce point sera amendé ici une fois l'écart validé par le mainteneur.
- Le cache Lua est invalidé après le commit, pour les tables écrites.
- Amendement (revue ARGUS A-15, 2026-11-22) : la garde des instructions qui modifient la session (`statement-guard.ts`) lit aussi le SQL sans commentaires, sans guillemets d'identifiant et sans commentaires de ligne. `GET_LOCK/**/(`, `"pg_advisory_lock"(1)` ou `pg_advisory_lock /* x */ (1)` ferment donc la connexion après usage, comme la forme simple. Une fausse détection ne coûte qu'une connexion rouverte.
- Précisions (revue G2 de A-15, 2026-11-22) : la lecture brute ne suffisait pas. Une ouverture de commentaire dans une chaîne (`SELECT '/*', pg_advisory_lock/**/(1)`) faisait disparaître le nom de la fonction, les commentaires imbriqués de PostgreSQL n'étaient pas suivis, un commentaire exécutable MySQL (`/*!GET_LOCK*/('l', 0)`, que le serveur exécute) était effacé, et un identifiant `U&"pg_\0061dvisory_lock"` n'était pas décodé. La garde ajoute donc des lectures du seul code (`statement-code.ts`) : chaînes (`'…'`, `E'…'`, `"…"` en mode MySQL, `$tag$…$tag$`) et commentaires effacés, commentaires exécutables déballés, identifiants cités gardés par leur nom, `U&"…"` décodé (avec `UESCAPE`). Comme le dialecte et le mode SQL ne sont pas connus, elle lit le texte de chaque façon plausible (antislash d'échappement ou non, `"` chaîne ou identifiant) et retient la plus prudente.
- Ce que la garde ne voit pas, par construction : le SQL dynamique (`EXECUTE format(...)` dans une fonction, une procédure ou un bloc `DO`, ce dernier fermant déjà la connexion), et une fonction utilisateur qui prend elle-même un verrou de session. Le SQL vient du code des ressources du serveur, pas des joueurs : c'est une limite d'hygiène du pool, pas une faille.
- Amendement (revue ARGUS A-04 et A-05, 2026-11-22) : `tx:model(M)` refuse un modèle dont l'adaptateur n'est pas celui de la transaction ; une relation vers un tel modèle lève à l'usage. Les requêtes du pool envoyées depuis le thread d'une transaction interactive ouverte (modèle non lié, `ORM.raw`, `ORM.transaction`) restent permises, hors transaction, et sont signalées par un avertissement en mode debug.
- Amendement (2026-12-18) : `ORM.interactive(fn, { retries = n })` relance `fn` en entier, dans une nouvelle session, quand la tentative a échoué sur `DEADLOCK` ou `SERIALIZATION_FAILURE` et que la session est close sans écriture (rollback confirmé par le pilote, ou `COMMIT` refusé par le serveur). `retries` vaut 0 par défaut (aucune relance) et 10 au plus. Jamais de relance après `LOCK_TIMEOUT` (MySQL ne défait que l'instruction qui attendait), après une erreur Lua de `fn`, ni après `COMMIT_UNKNOWN`, toujours levé. Pause entre deux tentatives : 25 ms doublées à chaque relance, plafonnées à 1 s, dont la moitié tirée au hasard ; chaque tentative a son propre délai de session. C'est le Lua qui relance, à la demande de l'appelant : le pilote ne rejoue toujours aucune requête (ADR 0010). Les effets de `fn` hors de la base sont refaits à chaque tentative, ce que la doc dit en gras.

## Conséquences

- Lire-décider-écrire et verrous de ligne possibles, avec un comportement identique sur MySQL et PG.
- Une ressource mal écrite ne peut pas épuiser le pool ni toucher la session d'une autre.
- Pas de savepoints en 2.0 : on ne continue pas une session après une erreur.
