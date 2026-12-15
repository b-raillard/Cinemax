# Onglet « Bibliothèque » — document de conception

> **Dépassé sur deux points le 2026-12-01 (décisions du propriétaire après validation ; le code et les fichiers de règles font foi) :**
> - **La bulle au second toucher est retirée** (elle doublait le menu du titre) : la rubrique se change par le menu du titre « Films ⌄ » et, sur iPad, par l'appui long sur la ligne « Bibliothèque » du volet. Lignes concernées : 33, 49, 55, 84, 86 et la question 1 (l. 156).
> - **Bouton Menu sur Apple TV** : la règle « depuis toute rubrique → Accueil » (question 5, l. 160) est remplacée par la règle de TOUS les onglets — contenu → ligne des rubriques → barre d'onglets sur l'onglet en cours → l'app se réduit ; jamais vers l'Accueil (voir § 6 et `Shared/Navigation/CLAUDE.md`).

Date : 2026-12-01. Branche : `claude/library-hub-tab`, posée sur `claude/live-tv-tab` (non fusionnée).
État : **validé par le propriétaire le 2026-12-01.** Les lignes marquées **[proposition]** étaient mes choix ; il les a validées (section 11, points 1 à 7).

## 1. Intention

Donner une place à l'onglet « TV » sur iPhone et iPad sans dépasser cinq onglets et sans sortir « Réglages » de la barre : Films, Séries, Collections et Playlists se rangent dans un seul onglet « Bibliothèque ». Rien n'est changé d'office : la fusion est un réglage, proposé par une page « Quoi de neuf ».

Sur Apple TV, la même fusion existe pour que l'expérience soit la même partout, à condition de ne pas ajouter de pression de télécommande.

## 2. Buts, hors périmètre, échecs à éviter

**Buts**
- Un onglet « Bibliothèque » qui remplace Films et Séries dans la barre, et donne aussi accès à Collections et Playlists.
- Activation par un réglage, par compte, et par une offre « Activer / Non merci » dans « Quoi de neuf ».
- Une offre « TV » dans « Quoi de neuf » : acceptée, « TV » entre dans le menu ; refusée, elle n'y entre pas.
- Un onglet « TV » ouvert sur un serveur sans TV en direct propose « Configurer » et « Retirer du menu ».

**Hors périmètre**
- La ligne « Ouvrir la TV » dans Réglages → TV en direct (non demandée).
- Tout changement des pages Films et Séries elles-mêmes (tri, filtres, héros, grille).
- Un sixième onglet sur iPhone ou iPad (règle R6 inchangée).

**Échecs à éviter**
- Un menu modifié sans que l'utilisateur l'ait demandé.
- Une pression de plus sur Apple TV pour atteindre le héros, « TV », « Recherche » ou « Réglages ».
- Un geste caché comme seul moyen de changer de rubrique.
- Un rechargement ou un squelette rejoué à chaque changement de rubrique.

## 3. Décisions du propriétaire (01/12)

- iPhone, Duo et iPad : variante « sous-menu » (toucher l'onglet propose les rubriques).
- Apple TV, barre du haut : les rubriques prennent la place du titre sur la ligne du tri (« piste 2 »), parce que c'est lisible d'emblée. Écartés : barre dépliée, clic sur l'onglet, sous-barre. Le volet latéral est acceptable.
- « Quoi de neuf » propose d'activer « TV » ; en cas de refus, « TV » n'entre pas dans le menu.
- Une page « Quoi de neuf » pour la fusion.
- Onglet « TV » sans TV configurée sur le serveur en cours : un bouton pour configurer, un bouton pour retirer « TV » du menu.

## 4. Approches essayées

Deux prototypes jetables ont tourné sur simulateur avant ce document.

**Apple TV (F4886AAA).** Rubriques à la place du titre dans `tvTopBar`. Avec `.defaultFocus($focus, rubriqueCourante, priority: .userInitiated)` posé sur la rangée après son `.focusSection()`, le premier « bas » depuis la barre d'onglets arrive sur la rubrique ouverte ; sans lui, sur la pastille la plus proche. Le héros reste à deux « bas ». Gauche et droite parcourent les rubriques puis le tri et « Filtres » sans changer la page ; seul le clic la change. Retenue.

**iPhone (100C3BBA), iPad (B5858AA8), Duo (29BF9705).**

| Mécanisme | Résultat vu |
|---|---|
| Second toucher sur l'onglet déjà ouvert → bulle ancrée à l'onglet (`Binding` sur `TabView(selection:)` appelé avec la même valeur, `Tab(...).popover` + `.presentationCompactAdaptation(.popover)`) | Marche sur les trois : au-dessus de la barre sur iPhone, sous l'onglet sur iPad, à gauche de la barre verticale sur le Duo fermé et ouvert |
| Menu dès l'arrivée sur l'onglet | Marche sur iPhone (non essayé ailleurs) |
| Appui long sur l'onglet | Ne marche pas dans la barre ; marche seulement dans le volet latéral de l'iPad (`.contextMenu`) |
| `TabSection` | Écartée : pas de menu déroulant dans la barre iPad, ordre du volet cassé, onglets en plus sur iPhone et Duo |
| Menu dans le titre de la page (`.toolbarTitleMenu`, « Films ⌄ ») | Marche partout |

Retenu **[proposition]** : la bulle au second toucher **et** le menu du titre. Le titre montre toujours la rubrique ouverte et permet d'en changer sans connaître le second toucher ; la bulle est le raccourci.

Non essayé : iPad en largeur compacte (Split View), VoiceOver, bouton Menu de la télécommande.

## 5. Modèle

- **Entrée de menu** : nouvel identifiant intégré `MenuEntry.libraryID = "library"`, destination `ResolvedTab.Destination.libraryHub`, titre `tab.library`, icône `books.vertical.fill`.
- **Réglage** : un booléen `libraryHub` dans `MenuProfile` (donc par compte, comme le reste du menu), absent = `false` au décodage. Un seul mutateur, `MenuConfigStore.setLibraryHub(_:)`, qui persiste puis recalcule les onglets. L'offre « Quoi de neuf » et le réglage passent tous deux par lui.
- **Résolution**, dans une fonction pure de `MenuTabPolicy` :
  - mode par défaut, fusion active : Accueil, Bibliothèque, [TV], Recherche, Réglages ;
  - mode « par type de contenu », fusion active : les entrées Films et Séries sont remplacées par une entrée Bibliothèque, placée là où se trouvait la première des deux ; elle est active si l'une des deux l'était ;
  - mode « par bibliothèque » : la fusion ne s'applique pas **[proposition]** — chaque bibliothèque du serveur y est déjà son propre onglet, et les regrouper n'a pas de sens unique (plusieurs bibliothèques de films, bibliothèques mixtes). Le réglage y est grisé avec une ligne d'explication.
- **« TV » sur iPhone et iPad en mode par défaut** : elle n'entre que sur accord explicite. Un second booléen de profil, `liveTvInBar`, posé par l'offre ou par le réglage ; `defaultIDs` l'ajoute si une place est libre (jamais six onglets). Sur Apple TV, rien ne change : « TV » rejoint seule la barre par défaut. R2 reste vraie : hors accord explicite, un menu personnalisé ne gagne jamais « TV ».
- **Anciens profils** : aucun ne porte ces champs ; ils se lisent comme « fusion inactive, TV non demandée », donc aucun menu existant ne change.
- La résolution ne rend jamais une barre vide (règle existante), et le basculement de la fusion ne franchit jamais la limite cinq ↔ six onglets.

## 6. La page « Bibliothèque »

Un écran `LibraryHubScreen`, simple vue dans la pile de navigation de l'onglet (pas de pile imbriquée).

- **Rubriques** : Films, Séries, Collections, Playlists, toujours les quatre et dans cet ordre **[proposition]** ; une rubrique vide montre son état vide existant.
- **Rubrique ouverte** : tenue par un coordinateur `@Observable` hissé au niveau de la racine (sur Apple TV, l'état local d'un onglet est perdu quand la barre se recompose). Mémorisée par compte : l'onglet rouvre la dernière rubrique.
- **Une seule rubrique montée à la fois**, mais les modèles de vue de Films et de Séries sont gardés par le coordinateur : revenir sur une rubrique ne recharge pas et ne rejoue pas le squelette. `MediaLibraryScreen` accepte pour cela un modèle fourni de l'extérieur.
- **Collections** : il n'existe pas d'écran listant toutes les collections. `LibraryFolderBrowseScreen` gagne une source `.collections` (requête globale des coffrets, celle de la rangée d'Accueil, sans limite de 20).
- **Playlists** : `LibraryFolderBrowseScreen(source: .playlists)`, tel quel.

### iPhone, iPad, Duo

- Titre de la page : la rubrique ouverte suivie d'un chevron ; le toucher ouvre le menu des quatre rubriques, la rubrique ouverte cochée.
- Second toucher sur l'onglet « Bibliothèque » : la même liste dans une bulle ancrée à l'onglet.
- Premier toucher (arrivée depuis un autre onglet) : ouvre la dernière rubrique, sans menu **[proposition]**.
- Second toucher alors qu'une fiche est poussée : retour à la racine de l'onglet, sans menu **[proposition]** (le système fait déjà ce retour ; ouvrir le menu en même temps brouille le geste).
- iPad, volet latéral : une seule ligne « Bibliothèque », avec les rubriques à l'appui long.
- Le bouton « Trier et filtrer » reste où il est pour Films et Séries ; le « + » des playlists aussi.

### Apple TV

- Barre du haut et volet latéral : un onglet « Bibliothèque ».
- Sur la ligne du tri, quatre pastilles Films · Séries · Collections · Playlists remplacent le titre ; le compteur, le tri et « Filtres » restent à droite pour Films et Séries.
- Style : celui des pastilles de portée de la Recherche (`TVFilterChipButtonStyle`, rubrique ouverte en `accentContainer` / `onAccentContainer`), avec un contour de focus nettement visible sur la pastille ouverte — c'était illisible dans le prototype.
- Premier « bas » depuis la barre : la rubrique ouverte. La page ne change qu'au clic. Après un clic, le focus reste sur la pastille choisie.
- **La ligne des pastilles reste affichée, à l'identique, pendant le chargement, l'erreur et l'état vide**, sinon le focus part dans la barre d'onglets (vu au prototype). Vaut aussi pour Collections et Playlists, qui n'ont aujourd'hui aucun élément focalisable hors de l'état chargé.
- Conséquence acceptée du réglage de focus : « haut » depuis le héros revient sur la rubrique ouverte, plus sur le tri (quelques crans à droite de plus).
- **Ligne fixe** (décision du propriétaire, 01/12, sous condition) : la ligne des pastilles, du tri et de « Filtres » reste affichée en haut pendant tout le défilement ; la navigation dans la page se fait comme aujourd'hui.
- **Bouton Menu** (décision du propriétaire, 01/12 — remplace la proposition 5, et vaut pour TOUS les onglets de l'Apple TV, Accueil compris) :
  - fiche ou sous-page ouverte : Menu la ferme, comme aujourd'hui ;
  - depuis le contenu d'une page à rubriques : le focus va sur la ligne des rubriques, sur la rubrique ouverte ;
  - depuis la ligne des rubriques, ou depuis le contenu d'une page sans rubriques (Accueil, Recherche, TV, Réglages à la racine) : le focus monte dans la barre d'onglets, sur l'onglet en cours ;
  - depuis la barre d'onglets : l'application se réduit.
  Menu ne bascule donc plus jamais sur l'onglet Accueil (comportement actuel de `TVBackPolicy` : `.switchTab(home)` hors Accueil, `.suspend` sur l'Accueil). À PROUVER par un essai avant de construire : poser le focus sur l'onglet en cours dans la barre alors que l'application gère elle-même Menu (`.onExitCommand` unique dans `MainTabView`).

## 7. Réglages

Réglages → Interface → Menu principal, en tête de page : une ligne « Regrouper Films, Séries, Collections et Playlists » (libellé à valider), active en mode par défaut et « par type de contenu », grisée en mode « par bibliothèque ». En mode par défaut sur iPhone et iPad, une seconde ligne « Afficher l'onglet TV », proposée seulement si la fusion est active (sinon la barre est pleine). Dans l'éditeur « par type de contenu », l'entrée « Bibliothèque » se déplace et se coche comme les autres.

## 8. « Quoi de neuf »

Une nouvelle version (2.9.0 **[proposition]**, la 2.8.0 a déjà sa page) avec deux pages, chacune en deux identifiants (iOS et tvOS) :

1. **Fusion** — offre « Activer / Non merci » → `setLibraryHub(true)`. Nouveau cas `WhatsNewOffer.libraryHub`.
2. **TV** — offre « Activer / Non merci » → « TV » entre dans le menu, y compris personnalisé. Nouveau cas `WhatsNewOffer.liveTvTab`. Refus : rien ne change.

Cas particuliers :
- **Serveur sans TV en direct** (décision du propriétaire, 01/12) : la page « TV » et la ligne « Afficher l'onglet TV » des Réglages ne sont proposées qu'aux **administrateurs**, seuls à pouvoir la configurer. Avec la TV sur le serveur, elles sont proposées à tous (hors profil à limite d'âge).
- Sur iPhone et iPad, si la fusion est refusée et que la barre est pleine, la page « TV » ne peut rien activer : elle s'affiche sans bouton, avec une phrase renvoyant à Réglages → Menu principal **[proposition]**.
- Sur Apple TV en menu par défaut, « TV » est déjà dans la barre quand le serveur la propose : la page s'affiche comme simple annonce.
- Mode « par bibliothèque » : la page de fusion n'est pas montrée.
- Les deux hôtes de l'écran (lancement et Réglages → Nouveautés) doivent recevoir `MenuConfigStore`.
- Les illustrations sont dessinées à partir de maquettes validées ; il n'en existe pas pour ces deux pages → à maquetter et à faire valider avant de coder cette partie.

## 9. Onglet « TV » sans TV en direct sur le serveur

Aujourd'hui l'onglet disparaît quand le serveur n'a pas de TV. Nouveau comportement : si l'utilisateur a **demandé** « TV » (offre acceptée, réglage, entrée cochée), l'onglet reste, et sa page affiche un état vide (décision du propriétaire, 01/12) :

- **Compte administrateur** : un bouton « Configurer », qui mène à la partie des Réglages où la TV en direct se configure.
- **Tous les comptes** : un bouton « Retirer du menu ». Il demande confirmation, et la confirmation dit où remettre l'onglet (Réglages → Interface → Menu principal).
- **Retrait confirmé** : « TV » sort du menu et l'application revient sur l'Accueil.

« Retirer du menu » défait exactement ce que l'acceptation a fait. Un profil à limite d'âge ne voit toujours pas « TV ». Sur Apple TV en menu par défaut, où « TV » arrive seule, rien ne change : pas de TV sur le serveur, pas d'onglet.

### Sources TV sur Apple TV (décision du propriétaire, 01/12)

Pour que « Configurer » mène au même endroit sur les trois appareils, la configuration des sources TV arrive sur Apple TV dans ce chantier. Le reste de l'administration sur Apple TV est un chantier à part ; la règle « admin iOS seulement » reste vraie pour tout le reste.

- Réglages → TV en direct est visible pour un administrateur sur Apple TV même sans TV sur le serveur (aujourd'hui masquée), avec la porte « Sources » à la place de la note renvoyant à l'iPhone.
- Une page Apple TV : liste des sources, ajout d'une source M3U (adresse, nom, nombre de tuners par rangées +/−, pas de `Stepper`), retrait avec `confirmationDialog`.
- Réutilisé tel quel : `AdminLiveTvViewModel`, `LiveTvSource`, `AdminAPI` (déjà compilés côté réseau ; leur garde `#if os(iOS)` est retirée, ainsi que celle de leurs tests), `GlassTextField` (branche tvOS), le dessin en place des pages de « Demandes » comme modèle.
- Hors Pro, comme sur iPhone et iPad. Le guide des programmes n'est configurable sur aucun appareil et reste hors périmètre.
- Règles tvOS à tenir : un élément focalisable dans chaque état, jamais `.disabled` sur la rangée en cours d'action, retour par `.tvBackAction`.

## 10. Vérification

- Décisions pures (`MenuTabPolicy`, résolution avec fusion, places libres, « TV » sur accord, retrait) verrouillées par des tests dans les deux cibles ; nouveaux cas d'offre testés comme `SeasonalOfferTests`.
- Chaque lot est regardé sur simulateur avant commit : iPhone, iPad (barre et volet), Duo fermé et ouvert, Apple TV, dans les trois modes de menu.
- À vérifier en vrai, non couvert par les prototypes : bouton Menu de la télécommande avec les pastilles, chargement lent réel, iPad en largeur compacte, VoiceOver sur la bulle et le menu du titre, Dynamic Type sur le libellé « Bibliothèque » dans la barre.
- Compilation Release des deux applications (limite du vérificateur de types sur `AppNavigation.body`).

## 11. Points tranchés et points ouverts

Points 1 à 7 : propositions **validées** par le propriétaire le 01/12. Point 8 : maquettes à lui soumettre avant le lot 7. Point 9 : non construit.

1. **Second toucher + menu du titre** sur iPhone, iPad et Duo : les deux, comme proposé ?
2. **Premier toucher** sur l'onglet : ouvrir la dernière rubrique (proposé), ou montrer le menu à chaque arrivée ?
3. **Mode « par bibliothèque »** : pas de fusion (proposé) ?
4. **Collections et Playlists toujours visibles**, même vides (proposé), ou masquées quand le serveur n'en a pas ?
5. **Bouton Menu sur Apple TV** : retour à l'Accueil depuis toute rubrique (proposé) ?
6. **Nom** : « Bibliothèque » désigne déjà une page de Réglages → Interface. Garder les deux (proposé) ou renommer l'une ?
7. **Page « TV » quand la barre est pleine** (fusion refusée sur iPhone ou iPad) : page sans bouton renvoyant aux Réglages (proposé) ?
8. **Illustrations** des deux pages : je prépare des maquettes à valider.
9. **En suspens, « on en parle après »** : la ligne « Ouvrir la TV » dans Réglages. (« Configurer » est tranché : administrateurs seulement, voir section 9.)

## 12. Lots

1. Modèle, résolution, réglage (aucun écran nouveau visible tant que le réglage est éteint).
2. Page « Bibliothèque » sur iPhone, iPad, Duo (titre-menu, bulle, volet).
3. Pastilles Apple TV et ligne maintenue pendant le chargement.
4. Rubrique Collections.
5. « TV » sur accord, état vide « Configurer / Retirer du menu ».
6. Sources TV sur Apple TV (page de configuration pour les administrateurs).
7. « Quoi de neuf » : deux pages, deux offres, version.

le lot 7 attend la validation des illustrations (point 8).
