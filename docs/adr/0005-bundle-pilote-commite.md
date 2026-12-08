# 0005. Bundle du pilote commité dans le dépôt

Statut : accepté (2026-11-21)

## Contexte

Les utilisateurs FiveM installent une ressource en la copiant puis en faisant `ensure`. Leur demander Bun ou une étape de build serait une source d'échecs. Le pilote est écrit en TypeScript.

## Décision

- `driver/build.ts` produit `dist/orvex-driver.js` avec `Bun.build` : CommonJS, cible Node 22, non minifié, sans dépendance runtime, bannière avec la version (lue dans `fxmanifest.lua`) et une garde ES5 qui répond `RUNTIME_UNSUPPORTED` si Node < 22.
- Le fichier est commité (`linguist-generated`) et listé en tête des `server_scripts`.
- Bun uniquement pour l'outillage (`bun ci`, `bun test`, `bun run build`), avec `packageManager` épinglé. Node 22 ne sert que de runtime pour les tests d'intégration.
  - État au 2026-12-08 : Node 22 sert de runtime aux tests du bundle : `bun run test:smoke` (sans base) et `bun run test:node22` (`driver/tests/integration/node22-smoke.ts`, contre les bases). Les autres tests d'intégration (`bun run test:integration`) tournent sous Bun.
- CI : `bun run build && git diff --exit-code dist/` (check obligatoire) et contrôle que le bundle ne contient ni `mysql2` ni `pg`.
- `lib/import.lua` n'exécute que les fichiers `.lua` du manifeste. `release.yml` copie `dist/` et vérifie sa présence.

## Conséquences

- `ensure orvexorm` suffit chez l'utilisateur.
- Chaque changement du pilote produit un diff de bundle à relire ; la reproductibilité du build doit être vérifiée en J0.
- Une PR qui modifie `src/` sans reconstruire `dist/` échoue en CI.
