# 0011. `ORM.getAdapter()` reste l'API publique d'accès au dialecte

Statut : accepté (2026-11-22, registre des questions ouvertes du plan 2.0, revue ARGUS A-12)

## Contexte

Le Studio (J11) doit parler la langue de la base : citer les identifiants, lister les tables, lire les colonnes. Ces règles vivent dans le dialecte, porté par l'adaptateur (`adapter.dialect`, ADR 0002). J11 a ajouté `ORM.getAdapter()`, qui renvoie l'adaptateur par défaut. La revue J11 a proposé une autre forme, `ORM.dialectInfo()`, en lecture seule, pour ne pas exposer un objet mutable. Le point est resté « à trancher » de J11 à la RC.

Faits au moment de trancher :

- `ORM.getAdapter()` est publié dans la rc.1 : référence `api/orm.md`, types `lib/types/orvexorm.d.lua`, guide de migration (la 1.x citait les identifiants par `Helpers.quoteId`, retiré ; le remplaçant documenté est `OrvexORM.getAdapter().dialect:quoteId(nom)`).
- `ORM.setAdapter(adapter)` existe depuis la 1.x : l'adaptateur par défaut est déjà remplaçable de l'extérieur. Un accès en lecture n'ouvre aucune surface nouvelle.
- `ORM.dialect()` renvoie déjà le nom du dialecte tiré de la chaîne de connexion, sans requête.
- Un `ORM.dialectInfo()` en lecture seule devrait recopier une partie du dialecte (fonctions de citation, requêtes d'introspection) et la tenir à jour à chaque ajout de capacité.

## Décision

- `ORM.getAdapter()` reste l'API publique. Elle renvoie l'adaptateur par défaut (le pilote intégré, ou celui de `ORM.setAdapter`) sans envoyer de requête ; son dialecte est `adapter.dialect`.
- `ORM.dialectInfo()` n'est pas ajouté. Le nom seul reste donné par `ORM.dialect()`.
- Contrat documenté : l'appelant lit l'adaptateur et son dialecte ; il ne le modifie pas. Pour le remplacer, il passe par `ORM.setAdapter`.

## Conséquences

- Aucun changement de code ni de comportement par rapport à la rc.1.
- Le Studio et le code utilisateur partagent la même porte d'entrée vers le dialecte ; une nouvelle capacité du dialecte est disponible sans nouvelle API.
- Une ressource peut toujours modifier l'objet renvoyé : c'est déjà possible par `ORM.setAdapter`, et le serveur FiveM fait confiance à ses ressources (voir « Frontière de confiance » dans le guide « Connexion et TLS »).
