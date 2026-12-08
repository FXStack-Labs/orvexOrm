# 0012. Versions de la documentation et préversions

Statut : accepté (2026-11-22, revue ARGUS A-06 puis revue G5). Remplace la règle « la doc affiche la dernière version publiée tant que le manifeste porte un suffixe `-dev` ».

## Contexte

`fxmanifest.lua` est la seule source de la version, et le site se redéploie à chaque push de `main` qui touche `docs/**` ou le manifeste. Pendant la bêta de la 2.0, la doc courante décrit déjà le pilote intégré, alors que la seule version stable est la 1.3.0 (oxmysql ou mysql-async). L'ancienne règle affichait la doc 2.0 sous l'étiquette « 1.3.0 » (A-06). La première correction (rc.1) ne traitait que le cycle `2.0.0-rc` : une version corrective en préparation (`2.0.1-dev`) aurait reçu l'étiquette « 2.0 (préversion) » et `check:i18n` aurait exigé une copie figée de la 2.0.0.

La 1.3.0 ne reçoit plus de correctifs de sécurité, et ceux de la 2.0 (journal et cache à coût quadratique, cache partagé entre adaptateurs) ne lui seront pas reportés.

## Décision

Règles appliquées par `docs/scripts/orvex-version.ts`, vérifiées par `bun run test` et `bun run check:i18n` :

- **Version stable** (`2.0.0`) : la doc courante porte ce numéro.
- **Préversion** : la doc courante n'est jamais étiquetée avec la version stable précédente. Une préversion `.0` donne « MAJOR.MINOR (préversion) » (`2.0.0-rc.1` → « 2.0 (préversion) », `2.1.0-dev` → « 2.1 (préversion) »). Une préversion corrective garde son numéro complet (`2.0.1-dev` → « 2.0.1 (préversion) »).
- **Copie figée** (`docs/versions.json`, `docs:version`) : obligatoire seulement pendant la préversion d'une **nouvelle version majeure**. La doc de la dernière version stable (première section `## [X.Y.Z]` du CHANGELOG) doit alors exister en français et en anglais, avec sa page `introduction`, cible du bandeau d'annonce. Une préversion de la même version majeure (`2.0.1-dev`, `2.1.0-rc.1`) n'en demande pas : la doc reste compatible.
- **`lastVersion` reste `current`** : `/docs/` montre toujours la doc de `main`. Pendant une préversion, un bandeau d'annonce donne la dernière version stable et le lien vers sa doc figée.
- **Les copies figées** portent toujours le bandeau « non maintenue » de Docusaurus, préversion ou non, et `noindex` (donc hors du sitemap) : elles reprennent la plupart des adresses de la doc courante, qui seule doit être indexée.
- La version du manifeste doit suivre la règle de `release.yml` (`MAJOR.MINOR.PATCH[-PRERELEASE]`) : elle est écrite dans le HTML de chaque page, le script refuse toute autre forme.

## Conséquences

- Après la 2.0.0 : la doc courante devient « 2.0.0 », la 1.3.0 reste publiée sous `/docs/1.3.0/` avec son bandeau, et le bandeau d'annonce disparaît. Les copies figées ne se retirent pas d'elles-mêmes : retirer la 1.3.0 de `versions.json` est une décision à part.
- Avant la préversion d'une version majeure suivante (`3.0.0-rc.1`), il faut figer la doc de la version stable en cours (`cd docs && bun run docusaurus docs:version X.Y.Z`, puis la copie anglaise), sinon `check:i18n` échoue. L'étape est dans la liste « Publier une version » de `CONTRIBUTING.md`.
  - État au 2026-12-08 : depuis que l'anglais est la langue source (`docs/docs/`), `docs:version` crée aussi la copie française (`docs/i18n/fr/docusaurus-plugin-content-docs/version-X.Y.Z`) ; il n'y a plus de copie anglaise à faire à la main, seulement à vérifier que les deux copies existent.
- Une version corrective ou mineure publiée en préversion montre sa doc à tous les lecteurs de `/docs/`, avec l'étiquette « préversion » : elle ne doit pas casser l'API de la version stable.
- État au 2026-12-08 : l'implémentation ne suit pas encore la règle « pas de copie figée pour une préversion de la même version majeure ». `tests/test_release.lua` exige la copie de la dernière stable pour toute préversion, et l'accueil (`docs/src/pages/index.tsx`) lie sa page `introduction` pendant toute préversion. Sans copie, la CI et le build de la doc échouent donc dès la première préversion de même majeure (`2.0.1-dev`, `2.1.0-rc.1`). Le cas actuel (`2.0.0-rc.1` avec la copie 1.3.0) n'est pas touché ; l'alignement reste à trancher par le mainteneur avant cette préversion.
