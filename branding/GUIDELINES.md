# OrvexORM — règles d'usage du logo

## 1. L'idée

**Hublot à lignes.** On garde l'anneau et le disque de l'ancien logo, et l'on découpe dans le disque deux lignes de table. Chaque ligne s'ouvre sur une clé ronde (l'identifiant), suivie de sa valeur. La ligne du haut est longue, celle du bas est courte.

## 2. Construction

Le symbole est dessiné sur un carré de 256 unités, centré en (128, 128). Il n'y a qu'un seul tracé, en `fill-rule="evenodd"`.

**Master (33 px et plus)**

- anneau : rayon extérieur 124, trait de 24 ;
- espace blanc entre l'anneau et le disque : 22 ;
- disque : rayon 78 ;
- deux lignes de 28 unités de haut, séparées de 22, remontées de 2 unités pour le centre optique ;
- clés : cercles de rayon 12, alignés verticalement, placés à 12 unités de leur barre ;
- barres : 70 unités de long en haut, 38 en bas, coins arrondis de 4 ;
- aucune découpe ne s'approche à moins de 13,40 unités du bord du disque (minimum fixé : 12).

**Coupe petite taille (32 px et moins)**

Elle est dessinée sur une grille de 14 × 14 cases posée sur le cercle du symbole (une case = 17,71 unités). Sur la tuile de 16 px, le symbole mesure 14 px : chaque case tombe sur un pixel entier ; sur la tuile de 32 px, sur deux pixels.

- anneau d'une case, espace blanc d'une case, disque de 10 cases de diamètre ;
- deux fentes de 2 cases de haut, séparées de 2, sans les clés, centrées verticalement (6 cases en tout) ;
- fente du haut de 6 cases, fente du bas de 3, alignées à gauche ;
- coins arrondis d'une demi-case ; marge minimale au bord du disque : 17,10 unités.

Les bords droits des fentes tombent sur les pixels : les fentes restent nettes à 16 et 32 px. Les cercles, eux, restent lissés : à 16 px, l'anneau et l'espace blanc d'un pixel paraissent un peu flous en diagonale. Dans la barre de navigation, Docusaurus affiche la tuile `logo.svg` à 32 px (symbole de 28 px) : une case de la grille y fait 2 px, la grille tombe donc sur les pixels. Le symbole seul, sans tuile, affiché à 16 px n'est pas calé non plus (son cercle y fait 15,5 px) : ses fentes y restent floues. À 16 px, préférer la tuile (`favicon.svg`, `symbol/orvexorm-symbol-small-on-tile.svg`).

## 3. Quel dessin à quelle taille

La taille est celle du symbole affiché (le cercle), en pixels CSS.

| Taille du symbole | Dessin | Fichiers |
|---|---|---|
| 32 px et moins | Coupe petite taille | `symbol/orvexorm-symbol-small-*.svg`, `symbol/orvexorm-symbol-small-on-tile.svg`, `icons/logo.svg`, `icons/logo-symbol.svg`, `favicon-16.png`, `favicon-32.png`, `favicon.svg` |
| De 33 à 127 px | Master | `symbol/orvexorm-symbol-*.svg`, `favicon-48.png`, lockups |
| 128 px et plus | Master | Mêmes fichiers. Les clés y sont bien visibles ; aucun dessin supplémentaire |

Les lockups contiennent toujours le master. Leur largeur minimale (section 5) garantit un symbole d'au moins 33 px : il n'y a donc jamais de lockup avec la coupe petite taille.

## 4. Fichiers

| Dossier | Contenu |
|---|---|
| `symbol/` | Master et coupe petite taille, chacun en noir, blanc, `#0a7c53` (fond clair), `#34d399` (fond sombre) et `#0d9467` (les deux thèmes) ; symbole `#34d399` sur tuile `#0d1512`, en master et en petite taille |
| `lockup/` | Horizontal et vertical, en `light`, `dark`, `black` et `white` |
| `icons/logo.svg` | Logo de la barre de navigation Docusaurus, 64 × 64, même format que l'actuel `docs/static/img/logo.svg` (tuile `rx="14"`) |
| `icons/logo-symbol.svg` | Symbole seul en `#0d9467`, lisible sur la barre claire et sur la barre sombre |
| `icons/web/` | `favicon.ico` (16, 32, 48), `favicon.svg`, `favicon-16/32/48.png`, `apple-touch-icon.png`, `icon-192.png`, `icon-512.png`, `maskable-512.png`, `site.webmanifest`, `head-snippet.html` |
| `presentation/` | Planches de contrôle et présentation, produites en local par `build.py` et non versionnées. Ce ne sont pas des fichiers de production |
| `src/` | `build.py` régénère le kit à partir de `geom.py` et `wordmark.frag`, mais il lui faut aussi les scripts externes du skill logo-design (`render_png`, `export_variants.py`, `presentation_board`), absents du dépôt : sans eux, le kit ne se régénère pas depuis ce seul dépôt |

Les deux mots du logotype sont vectorisés : « Orvex » en Ubuntu Sans Bold, « ORM » en Ubuntu Sans Regular. Aucune police n'est nécessaire pour afficher les fichiers.

## 5. Lockups, zone de protection et tailles minimales

**X = l'anneau + l'espace blanc = 46 unités** sur le symbole de 256, soit environ 19 % de son diamètre.

- Garder au moins X de vide autour du symbole seul comme autour des lockups.
- Lockup horizontal : le symbole y est à 87 % de sa taille de référence ; 52 unités séparent le symbole du « O » d'Orvex.
- Lockup vertical : 44 unités entre le bas du symbole et le haut des capitales.
- Ne jamais recomposer un lockup à la main : utiliser les fichiers fournis.

| Élément | Minimum | Pourquoi |
|---|---|---|
| Symbole seul | 16 px | Coupe petite taille jusqu'à 32 px |
| Lockup horizontal | 140 px de large | Le symbole y mesure alors au moins 33 px (rapport largeur/hauteur 3,94) |
| Lockup vertical | 100 px de large | Le mot reste lisible ; le symbole y dépasse largement 33 px |

En dessous de ces largeurs, utiliser le symbole seul.

## 6. Couleurs

| Rôle | HEX | RVB |
|---|---|---|
| Vert sur fond clair (couleur primaire de la doc, thème clair) | `#0a7c53` | 10, 124, 83 |
| Vert sur fond sombre (couleur primaire de la doc, thème sombre) | `#34d399` | 52, 211, 153 |
| Vert pour un fichier unique sur les deux thèmes | `#0d9467` | 13, 148, 103 |
| Tuile | `#0d1512` | 13, 21, 18 |
| Logotype sur fond clair | `#17181a` | 23, 24, 26 |
| Logotype sur fond sombre | `#ececee` | 236, 236, 238 |
| Noir / blanc | `#000000` / `#ffffff` | — |

Contrastes WCAG, calculés par `build.py`. Un élément graphique doit atteindre au moins 3:1 ; les valeurs en gras sont en dessous.

| Couleur | `#ffffff` | `#fcfcfc` | `#0b0c0e` | `#0d1512` | `#1b1b1d` |
|---|---|---|---|---|---|
| `#0a7c53` | 5,22 | 5,09 | 3,75 | 3,55 | 3,29 |
| `#34d399` | **1,92** | **1,87** | 10,18 | 9,64 | 8,95 |
| `#0d9467` | 3,85 | 3,76 | 5,08 | 4,81 | 4,46 |
| `#17181a` | 17,77 | 17,32 | **1,10** | **1,04** | **1,03** |
| `#ececee` | **1,18** | **1,15** | 16,59 | 15,71 | 14,58 |

- `#34d399` ne se pose jamais sur un fond clair.
- `#0a7c53` passe sur fond sombre mais y paraît terne : préférer `#34d399`.
- `#0d9467` sert seulement quand un même fichier doit tenir sur les deux thèmes (barre de navigation, favicon SVG sans tuile).

Le symbole reste toujours d'une seule couleur : l'anneau et le disque ne prennent jamais deux teintes différentes. Aucun dégradé, aucune ombre, aucun contour.

## 7. Fonds autorisés

- Blanc et blanc cassé : `#0a7c53`, ou noir.
- Fonds sombres (`#0b0c0e`, `#0d1512`, `#1b1b1d`) : `#34d399`, ou blanc.
- Tuile `#0d1512` aux coins arrondis (56 sur 256, soit 14 sur 64) : symbole `#34d399` à 87,5 % du côté (14 px sur 16) pour le favicon et la barre de navigation, à 72 % sur les icônes d'écran d'accueil. La tuile occupe tout le fichier, sans marge transparente.
- Photos et fonds chargés : uniquement sur la tuile.

## 8. À ne pas faire

- Prolonger une barre jusqu'à l'espace blanc ou jusqu'à l'anneau : on lit un G, un 6, un E ou un €.
- Inverser l'ordre des lignes (courte en haut) : l'ensemble tourne au visage.
- Décaler une clé par rapport à l'autre : les deux lignes forment alors un S ou un Z.
- Ajouter une troisième ligne : on retombe sur l'icône « menu ».
- Mettre les clés dans la coupe petite taille, ou retirer les clés du master.
- Déformer, faire pivoter ou retourner le symbole.
- Colorer l'anneau et le disque de deux couleurs différentes.
- Changer l'espace entre le symbole et le mot, ou recomposer le mot dans une autre police.

## 9. Fichiers web

Le site de documentation est servi sous `/orvexOrm/` (`baseUrl` de `docs/docusaurus.config.ts`), et Docusaurus publie `docs/static/` à la racine du site. Tous les fichiers web vont donc dans `docs/static/img/`, à côté des actuels `favicon.ico` et `logo.svg`, et sont servis sous `/orvexOrm/img/`, pour les deux langues du site.

| Fichier du kit | Destination | Remarque |
|---|---|---|
| `icons/logo.svg` | `docs/static/img/logo.svg` | Remplace le fichier actuel ; `navbar.logo.src: 'img/logo.svg'` ne change pas |
| `icons/web/favicon.ico` | `docs/static/img/favicon.ico` | Remplace le fichier actuel ; `favicon: 'img/favicon.ico'` ne change pas |
| `icons/web/favicon.svg`, `apple-touch-icon.png`, `icon-192.png`, `icon-512.png`, `maskable-512.png`, `site.webmanifest` | `docs/static/img/` | Nouveaux fichiers |

`icons/web/head-snippet.html` donne les balises correspondantes, avec des chemins préfixés par `/orvexOrm/` :

```html
<link rel="icon" href="/orvexOrm/img/favicon.ico" sizes="16x16 32x32 48x48">
<link rel="icon" href="/orvexOrm/img/favicon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/orvexOrm/img/apple-touch-icon.png">
<link rel="manifest" href="/orvexOrm/img/site.webmanifest">
<meta name="theme-color" content="#0d1512">
```

Dans `docs/docusaurus.config.ts`, la ligne `favicon` produit déjà la première balise ; les autres s'ajoutent avec `headTags` :

```ts
  headTags: [
    {tagName: 'link', attributes: {rel: 'icon', href: '/orvexOrm/img/favicon.svg', type: 'image/svg+xml'}},
    {tagName: 'link', attributes: {rel: 'apple-touch-icon', href: '/orvexOrm/img/apple-touch-icon.png'}},
    {tagName: 'link', attributes: {rel: 'manifest', href: '/orvexOrm/img/site.webmanifest'}},
    {tagName: 'meta', attributes: {name: 'theme-color', content: '#0d1512'}},
  ],
```

Dans `site.webmanifest`, les chemins des icônes sont relatifs au manifeste : ils pointent donc vers `/orvexOrm/img/`.

Dans `favicon.ico`, les images 16 et 32 px viennent de la coupe petite taille sur tuile, l'image 48 px du master sur tuile. `favicon.svg` est la coupe petite taille sur tuile, comme `icons/logo.svg`, car un onglet l'affiche en 16 ou 32 px. Les icônes 180, 192 et 512 px utilisent le master sur une tuile pleine (le système arrondit lui-même les coins) ; l'icône `maskable` garde le symbole dans la zone sûre.

Pour une barre de navigation sans tuile, utiliser `logo.src` avec `symbol/orvexorm-symbol-small-green-light-bg.svg` et `logo.srcDark` avec `symbol/orvexorm-symbol-small-green-dark-bg.svg`, copiés dans `docs/static/img/`, ou le fichier unique `icons/logo-symbol.svg`.

## 10. Police et licence

Le logotype est tracé avec **Ubuntu Sans** (Canonical, dessinée par Dalton Maag), à partir du fichier installé `UbuntuSans[wdth,wght].ttf`, version 1.006 (paquet `fonts-ubuntu`). Sa table de noms indique « Licensed under the Ubuntu Font Licence 1.0 » et renvoie à ubuntu.com/legal/font-licence.

Le texte complet de la licence UFL 1.0 a été relu dans `/usr/share/doc/fonts-ubuntu/copyright`. Le préambule dit que l'obligation de rester sous cette licence « does not require any document created using the fonts or their derivatives to be published under this licence, as long as the primary purpose of the document is not to be a vehicle for the distribution of the fonts ». La condition 4 dit la même chose : la licence « does not affect any document created using the Font Software ». Un logo dont les lettres sont vectorisées ne distribue aucun fichier de police : cet usage est donc permis par la licence.

Ce constat ne remplace pas l'avis d'un juriste. Le nom « Ubuntu » est une marque de Canonical : il ne doit pas apparaître dans le logo ni dans la communication du projet, ce qui est le cas ici. Une recherche d'antériorité reste à faire avant tout dépôt de marque du symbole.
