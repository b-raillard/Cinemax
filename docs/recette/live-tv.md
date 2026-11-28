# TV en direct — cahier de test d'intégration (PR 1 : le lecteur)

Ce cahier vérifie le lecteur en direct de bout en bout : app, serveur Jellyfin, flux. Les règles et les mesures de référence sont dans `docs/rules/live-tv.md`.

## Comment le lire

- **Moyen** : `banc` = simulateur contre le serveur de banc, pilotable par script ; `appareil` = vrai iPhone / Apple TV, à la main ; `tuner` = vrai tuner (HDHomeRun ou équivalent).
- **Résultat** : `OK`, `KO` (avec le constat), `non joué` (avec la raison). La colonne porte la date du dernier passage.
- Un cas `KO` ou `non joué` n'est jamais une garantie : il reste ouvert.

## Préparation

| | |
|---|---|
| Serveur 10.11 | conteneur `jf-bench`, `http://127.0.0.1:8096`, tuner M3U `/config/livetv/test.m3u`, guide `/config/livetv/guide.xml` (48 créneaux de 30 min, à régénérer s'ils sont passés) |
| Serveur 12 | conteneur `jf12-spike`, `http://127.0.0.1:8196`, même tuner M3U |
| Flux de test | `~/jf-bench/livehls/start.sh` (deux mires en boucle servies par le Mac), `stop.sh` pour couper la source |
| Simulateurs | iPhone `100C3BBA`, iPad `B5858AA8`, Duo `29BF9705`, Apple TV `F4886AAA` — aucun autre |
| Comptes | comptes de banc uniquement ; jamais « reviewer », jamais le compte personnel |
| Entrée dans l'app | Réglages → Debug → « Chaînes (essai) », ou un « Lire sur… » envoyé au simulateur (`POST /Sessions/{id}/Playing`) |
| Témoin serveur | journal de `jf-bench` : lignes « consumer count is now N » — une ouverture = +1, une fermeture = −1 |

Règles de conduite : après chaque cas, `POST /Sessions/{id}/Playing/Stop` puis attendre 3 s avant de tuer l'app (sinon un flux reste ouvert). Ne jamais fermer un flux à la main (`/LiveStreams/Close`) pendant un cas : cela fausse le compte. Relever le compte de consommateurs avant et après chaque série.

## 1. Ouverture et lecture

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| OUV-01 | Ouvrir une chaîne depuis « Chaînes (essai) » sur iPhone | Image en moins de 4 s ; habillage en direct (pastille « EN DIRECT », nom, numéro, programme) ; pas de barre de déplacement, d'horloge, de ±10 s, de vitesse, de chapitres | banc | OK (28/11) : ouvert en 2,6 s (moteur ; commande → image estimée ≈ 3,1 s) ; pastille, nom, numéro, programme ; ni barre de déplacement, ni horloge, ni ±10 s, ni vitesse, ni chapitres (iPhone, deck du mode table simulé, voir notes) |
| OUV-02 | Même cas sur Apple TV | Idem ; aucun déplacement possible à la télécommande (gauche / droite ne font que montrer l'habillage) | banc | OK (28/11) : ouvert en 2,4 s ; gauche / droite n'ont fait que montrer l'habillage, aucun déplacement |
| OUV-03 | Même cas sur iPad | Idem | banc | OK (28/11) : ouvert en 2,4 s ; habillage en direct complet, rien d'un film (capture) |
| OUV-04 | Même cas sur Duo, ouvert à plat puis en mode table | Lecture dans les deux postures ; en mode table, titre court (nom, puis « numéro · programme ») | banc | OK (28/11) : à plat ouvert en 2,7 s ; en mode table (contrôle de posture : demi-ouvert 100°, portrait) « Banc Direct » / « 1 · Le journal du banc » (captures plat / table) |
| OUV-05 | Ouvrir une chaîne avec « Lecteur natif » activé | La chaîne s'ouvre quand même dans le lecteur VLC | banc | OK (28/11) : « Lecteur natif » activé sur Apple TV → `engine=native, presenter=vlc` ; réglage retiré ensuite |
| OUV-06 | Regarder une chaîne 60 s | Lecture continue, aucune roue d'attente, aucune relance dans le journal | banc | OK (28/11) : 156 s, aucune roue d'attente, aucune relance |
| OUV-07 | Ouvrir une chaîne, attendre la fin du programme en cours | Le titre du programme change ; un programme terminé n'est jamais affiché | banc | OK (28/11) : « Le journal du banc » → « Mire en direct » à 9:10, « Sintel » → « Big Buck Bunny » à 9:30, sans réouverture |
| OUV-08 | Fermer le lecteur | Le compte de consommateurs revient à sa valeur de départ ; exactement une fermeture dans le journal | banc | OK (28/11) : ✕ → une seule fermeture, compte 1 → 0 |
| OUV-09 | Ouvrir un film après une chaîne | Le film retrouve l'habillage normal (barre, ±10 s) ; ouverture et reprise inchangées | banc | OK (28/11) : film repris à 388 s, habillage normal (barre, ±10 s) |
| OUV-10 | Écouter le son d'une chaîne | Son présent, synchronisé avec l'image | appareil | à jouer sur appareil |

## 2. Zapping

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| ZAP-01 | Dix « chaîne suivante » espacés (iPhone) | Médiane commande → image sous 3 s ; chaque fermeture précède l'ouverture suivante ; aucune relance | banc | OK (28/11, second passage) : médiane 2,26 s (10/10, min 2,19, max 2,32), aucune relance |
| ZAP-02 | Même mesure sur Apple TV | Médiane sous 3 s | banc | OK (28/11) : médiane 2,28 s (10/10) |
| ZAP-03 | Cinq « suivante » en 1,5 s | Arrivée sur la cinquième voisine ; un seul flux reste ouvert | banc | OK (28/11) : arrivée sur Banc Ciné, 5 ouvertures / 5 fermetures, un seul flux restant |
| ZAP-04 | « Suivante » sur la dernière chaîne, « précédente » sur la première | Bouclage : dernière → première et inversement | banc | OK (28/11) : bouclage dans les deux sens (Apple TV) |
| ZAP-05 | Zapper avec le serveur limité à un flux (`TunerCount = 1`) | Dix zappings réussis ; jamais deux flux ouverts en même temps | banc | OK (28/11) : `TunerCount = 1`, 10/10, médiane 2,28 s, 11 ouvertures / 11 fermetures strictement alternées, aucun `LiveTvConflictException` ; `TunerCount` remis à 0 |
| ZAP-06 | Apple TV, habillage masqué : haut / bas | Zappe sans montrer l'habillage ; une pastille nomme la chaîne | banc | OK (28/11) : haut / bas zappent habillage masqué, la pastille nomme la chaîne (capture) |
| ZAP-07 | Zapper vers une chaîne dont la source est coupée (tuner M3U : le serveur accepte l'ouverture sans interroger la source) | Le flux meurt après l'ouverture : une seule renégociation, puis « La chaîne ne répond plus » sur la chaîne VISÉE ; pas de retour automatique | banc | OK (28/11) : une renégociation puis « La chaîne ne répond plus » sur la chaîne visée ; attendu réécrit le 28/11 sur décision du propriétaire (voir notes) |
| ZAP-08 | Zapper pendant qu'un minuteur de veille court | Le minuteur n'est pas relancé par le zapping | banc | OK (28/11) : minuteur 15 min armé à l'ouverture (09:23:47), zappings à 09:27:15 et 09:33:07, pause et « Toujours là ? » à 09:38:47 |
| ZAP-09 | Zapper à la télécommande Siri Remote, pouce posé sur le pavé | Aucun zapping involontaire ; un appui maintenu ne zappe pas en rafale | appareil | à jouer sur appareil |
| ZAP-10 | Zapper sur un vrai tuner à un seul flux | Le tuner accepte la chaîne suivante à chaque fois | tuner | à jouer sur un vrai tuner |
| ZAP-11 | Zapper vers une chaîne dont le serveur REFUSE l'ouverture (tuner occupé ou injoignable) | « Impossible d'ouvrir … », puis retour sur la chaîne précédente, une seule fois | tuner | à jouer sur un vrai tuner |

## 3. Panneau « Chaînes »

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| PAN-01 | Ouvrir le panneau sur iPhone | Liste dans l'ordre de l'app (favoris d'abord), chaîne en cours marquée, programme et avancement ; jamais de feuille vide | banc | OK (28/11) : ordre de l'app (1, 2 ; aucun favori sur le banc), chaîne en cours « À l'écran », programme et avancement (iPhone, deck) |
| PAN-02 | Choisir une autre chaîne dans le panneau | Le panneau se ferme, la chaîne s'ouvre | banc | OK (28/11) : panneau fermé, Banc Ciné ouverte en 2,3 s (Duo, mode table) |
| PAN-03 | Choisir la chaîne déjà à l'écran | Le panneau se ferme, rien n'est rouvert côté serveur | banc | OK (28/11) : panneau fermé, aucune ligne côté serveur (Duo, mode table) |
| PAN-04 | Apple TV : « sélection » habillage masqué | La bande de chaînes apparaît, le focus est sur la chaîne en cours | banc | OK (28/11) : « sélection » habillage masqué → bande de chaînes, focus sur Banc Ciné (« À L'ÉCRAN ») (capture) |
| PAN-05 | Ouvrir le panneau sur iPad et sur Duo en mode table | Panneau lisible, rien ne déborde | banc | non joué (28/11) : iPad — l'habillage se masque (4 s) avant que le second toucher de l'outil n'arrive — le même toucher échoue sur l'habillage d'un film, ce n'est pas la rangée ; Duo en mode table vu OK (lisible, rien ne déborde, capture) |
| PAN-06 | Serveur avec des logos de chaînes | Logos affichés ; initiales pour une chaîne sans logo | tuner | à jouer sur un vrai tuner |
| PAN-07 | Parcourir le panneau avec VoiceOver | Le panneau est seul lisible tant qu'il est ouvert ; chaque ligne annonce numéro, nom, programme ; les annonces de zapping ne se coupent pas | appareil | à jouer sur appareil |

## 4. Pause et reprise

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| PAU-01 | Pause 5 s puis lecture | Une fermeture et une ouverture ; reprise au direct (pas d'image déjà vue) en moins de 3 s | banc | OK (28/11) : reprise en 2,1 s ; horloge de la mire 01.44 → 09.88 pour 9,77 s réelles (au direct) |
| PAU-02 | Pause 15 s puis lecture | Idem | banc | OK (28/11) : reprise en 2,3 s ; 15.32 → 35.72 pour 19,59 s réelles |
| PAU-03 | Mettre en pause, verrouiller, réveiller | La chaîne reste en pause ; elle ne repart pas seule | banc | OK (28/11) : verrouillage du simulateur ~40 s, la chaîne est restée en pause |
| PAU-04 | Pause pendant une réouverture en cours | La chaîne s'ouvre puis se met en pause | banc | OK (28/11) : la chaîne s'ouvre puis se met en pause |
| PAU-05 | Pause 5 s sur un film | Reprise sur place, à la même position | banc | OK (28/11) : reprise sur place, 406 → 409 s |
| PAU-06 | Pause depuis la fenêtre image dans l'image | Reprise correcte ; aucun retour en arrière visible | appareil | à jouer sur appareil |
| PAU-07 | Boutons ±15 s de la fenêtre image dans l'image sur une chaîne | Sans effet | appareil | à jouer sur appareil |

## 5. Coupures et erreurs

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| ERR-01 | Couper la source (`stop.sh`) pendant la lecture | Une seule renégociation, puis l'alerte « La chaîne ne répond plus » en moins de 15 s ; le compte de consommateurs revient à 0 | banc | OK (28/11, second passage) : Apple TV ; une renégociation, alerte « La chaîne ne répond plus » 9,7 s après la coupure, compte revenu à sa valeur de départ (capture) |
| ERR-02 | « Réessayer » après avoir relancé la source | La chaîne rouvre | banc | OK (28/11) : « Réessayer » → chaîne rouverte en 2,3 s |
| ERR-03 | Alerte affichée : envoyer lecture, pause + lecture, chaîne suivante | Rien ne s'ouvre derrière l'alerte, elle reste affichée | banc | OK (28/11) : lecture, pause + lecture, suivante → rien ne s'ouvre (`NextTrack → notApplicable`), alerte toujours affichée |
| ERR-04 | Couper la source avec le sélecteur de pistes ouvert | Le sélecteur se ferme, l'alerte est visible | banc | OK (28/11) : sélecteur fermé, alerte visible (capture) |
| ERR-05 | Couper la source pendant une pause | Pas d'alerte, pas de relance ; la prochaine lecture rouvre au direct | banc | OK (28/11) : ni alerte ni relance pendant la pause ; la lecture suivante rouvre au direct |
| ERR-06 | 60 s en arrière-plan (autre app devant) | La lecture continue, aucun événement serveur | banc | OK (28/11) : 62 s en arrière-plan, lecture continue, aucun événement serveur |
| ERR-07 | Verrouiller l'appareil 2 min pendant une chaîne, déverrouiller | La chaîne reprend au direct ou reste lisible ; jamais deux flux ouverts | appareil | à jouer sur appareil |
| ERR-08 | Tuer l'app pendant la lecture | Constat seulement : le flux reste ouvert côté serveur (aucun client ne peut le fermer) | banc | OK (28/11) : constat — app Apple TV tuée en lecture, le flux de Banc Direct reste ouvert côté serveur (aucune fermeture 26 s après ; id dans les notes) |

## 6. Flux côté serveur

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| SRV-01 | Trente ouvertures / fermetures enchaînées (zappings compris) | Autant de fermetures que d'ouvertures ; compte final égal au compte de départ | banc | OK (28/11) : Apple TV, une ouverture puis 29 zappings → 30 ouvertures / 30 fermetures strictement alternées, compte final 0, aucune relance (et 255 / 255 sur toute la journée avant ERR-08) |
| SRV-02 | Deux spectateurs sur la même chaîne, l'un zappe | L'autre continue ; comptes 2 → 1 → 0 | banc | OK (28/11) : iPhone + Duo sur Banc Ciné (2), le Duo zappe (1, l'iPhone continue), l'iPhone s'arrête (0) |
| SRV-03 | Rejouer OUV-01, ZAP-01, PAU-01, ERR-01 et SRV-01 contre Jellyfin 12 | Mêmes résultats ; jamais de double décompte | banc | OK (28/11) : iPad sur `jf12-spike` (12.0.0) — OUV-01 ouvert en 2,4 s (moteur ; commande → image entre 3,1 et 4,1 s, l'envoi n'étant daté qu'à la seconde ; l'ouverture d'ERR-01, datée, donne ≈ 2,8 s) ; ZAP-01 médiane 2,31 s (10/10, un seul zapping à 5,3 s : première négociation de Banc Ciné, 3 s) ; PAU-01 une fermeture + une ouverture, reprise 2,2 s ; ERR-01 alerte 9,5 s après la coupure, compte 0 ; SRV-01 30 ouvertures / 30 fermetures alternées ; jamais de double décompte |
| SRV-04 | Profil avec limite d'âge : ouvrir une chaîne | Refus avant toute ouverture côté serveur | banc | OK (28/11) : limite « Jusqu'à 12+ » posée dans Confidentialité et sécurité (iPhone), app relancée (limite toujours cochée) ; Banc Direct envoyée seule depuis l'Accueil → « Contenu restreint » (capture), aucune négociation dans le journal de l'app, aucune ouverture côté serveur ; limite retirée (« Sans restriction ») |

## 7. Un seul lecteur vivant

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| UNI-01 | Apple TV : deux « Lire sur… » de deux chaînes à 50 ms, arrêt après 8 s (10 paires) | Un seul lecteur, la seconde chaîne ; rien ne joue après l'arrêt ; comptes revenus au départ | banc | OK (28/11, second passage) : 10 paires, écran d'accueil propre après l'arrêt final (capture) ; chaque lecteur présenté libéré, aucun « closed without its own dismissal path » ; comptes revenus au départ |
| UNI-02 | Apple TV : film puis chaîne à 50 ms (5 paires) | Idem | banc | OK (28/11, second passage) : 5 paires, écran propre après l'arrêt (capture), chaque lecteur libéré, comptes revenus au départ |
| UNI-03 | Apple TV : deux films différents à 50 ms (5 paires) | Idem | banc | OK (28/11, second passage) : 5 paires, écran propre après l'arrêt (capture), chaque lecteur libéré ; une paire est passée par le remplacement DANS la chaîne (jamais vu avant), libéré lui aussi |
| UNI-04 | Apple TV, « Lecteur natif » : deux fois le même film à 50 ms (5 paires) | Un seul lecteur ; l'arrêt l'arrête ; l'envoi suivant du même film joue | banc | OK (28/11, second passage) : 5/5, un seul lecteur natif par paire, `/Stop` appliqué à chaque fois, écran d'origine propre après l'arrêt (capture) ; « en cours » du serveur vide à 8 s dans 4 paires = l'artefact connu |
| UNI-05 | Apple TV, « Lecteur natif » : envoi d'un film, arrêt à distance, renvoi (3 cycles) | Un arrêt signalé par cycle ; chaque renvoi joue | banc | OK (28/11, second passage) : 3 cycles, 3 arrêts signalés, chaque renvoi joue, écran propre ensuite |
| UNI-06 | iPhone : deux chaînes à 50 ms (5 paires), film puis chaîne (5 paires) | Un seul lecteur à l'écran ; chaque ouverture a sa fermeture | banc | OK (28/11, second passage) : iPhone, 5 paires de chaînes + 5 film puis chaîne, avec le deck du mode table simulé (réglages trouvés) ET sans (clés retirées pour le passage, remises après) : écran d'accueil propre après chaque arrêt final (captures), chaque lecteur présenté libéré (37/37 sur l'iPhone), aucun écran mort |
| UNI-07 | Lancer une lecture pendant qu'une autre joue déjà à l'écran | L'ancienne se ferme, la nouvelle s'ouvre, sans question « Quitter la séance ? » | banc | OK (28/11, second passage) : iPhone, avec et sans le deck : l'ancien fermé et libéré, le nouveau ouvert, aucune question, accueil propre après l'arrêt |
| UNI-08 | iPhone, lecteur natif en image dans l'image, puis nouvelle lecture | La fenêtre image dans l'image n'est pas fermée | appareil | à jouer sur appareil |

## 8. Entrées et réglages

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| ENT-01 | « Lire sur… » d'une chaîne vers l'iPhone | Le lecteur s'ouvre directement, sans fiche ; à la fermeture, retour à l'écran d'origine | banc | OK (28/11) : depuis Recherche, le lecteur s'ouvre directement (aucune fiche visible à 1 s) ; ✕ → retour sur Recherche |
| ENT-02 | Même cas vers l'Apple TV | Idem | banc | OK (28/11) : depuis l'Accueil, le lecteur s'ouvre directement ; arrêt → retour sur l'Accueil |
| ENT-03 | Commandes à distance pendant une chaîne : pause, lecture, suivante, précédente, déplacement | Pause / lecture / zapping appliqués ; le déplacement est refusé | banc | OK (28/11) : pause, lecture (réouverture au direct), suivante, précédente appliquées ; `Seek` → `notApplicable` |
| ENT-04 | Écran verrouillé et Centre de contrôle pendant une chaîne | Titre de la chaîne, pas de barre de progression ; suivante / précédente zappent | appareil | à jouer sur appareil |
| ENT-05 | Bouton Menu de la télécommande pendant une chaîne | Ferme le panneau s'il est ouvert, sinon le lecteur | appareil | à jouer sur appareil |

## 9. Performance et tenue

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| PER-01 | Première ouverture d'une chaîne (5 mesures) | Médiane sous 4 s | banc | OK (28/11) : 5 premières ouvertures (iPad), ouvert en 2,3 s à chaque fois (commande → image ≈ 2,9 s) |
| PER-02 | Lecture continue 4 min | Aucune roue d'attente, aucune relance | banc | OK (28/11) : 4 min (Apple TV), aucune roue d'attente après l'ouverture, aucune relance |
| PER-03 | Zapping sur un vrai iPhone et un vrai Apple TV | Sous 3 s | appareil | à jouer sur appareil |
| PER-04 | Lecture d'une heure sur Apple TV | Aucun gel, aucune dérive | appareil | à jouer sur appareil |

## Hors périmètre de cette version

Enregistrements, grille horaire, retour en arrière sur le direct, « Regarder ensemble » sur une chaîne, envoi d'une chaîne vers un autre appareil, onglet TV (PR 2), administration des sources (PR 3).

## Notes de passage

### 28/11 — premier passage complet

- **Build** : `712fa52d` + le diff du tour A (non commité) : garde `!Task.isCancelled` dans `consumeIntentPlaybackRequest`, compteur `deepLinkRequest` dans `MainTabView`, deux précisions de doc. Compilé en Debug pour les simulateurs.
- **Serveurs** : `jf-bench` 10.11 (`127.0.0.1:8096`) ; `jf12-spike` 12.0.0 (`127.0.0.1:8196`, même tuner M3U, sans guide) pour SRV-03, l'iPad connecté par Quick Connect avec le compte de banc `bench` (approbation par l'API, aucun mot de passe saisi).
- **Simulateurs** : iPhone `100C3BBA`, iPad `B5858AA8`, Duo `29BF9705`, Apple TV `F4886AAA`. Réglages trouvés et laissés tels quels : iPhone en français avec `debug.simulateTabletop` et `player.tabletopHUDLocked` déjà posés (les cas iPhone ont donc tourné avec le deck du mode table simulé, verrouillé), Duo avec `player.tabletopHUDLocked`, iPad sans langue d'app (anglais, celle de l'appareil), « Lecteur natif » absent partout.
- **Guide** : régénéré en créneaux de 10 min (de 07:30Z sur 3 h, puis 30 min jusqu'au 29/11 07:30Z) pour voir des changements de programme pendant le passage ; laissé tel quel.
- **Entrée** : par `POST /Sessions/{id}/Playing` (PlayNow), prévu par la préparation ; panneau, ✕, glisser et `Réglages` au toucher. Les temps « ouvert en N s » sont ceux du moteur ; commande → image ≈ +0,5 à 0,6 s.
- **Témoin « en cours » du serveur** : après une paire à 50 ms ou un zapping, l'arrêt du lecteur remplacé arrive ~2–3 s APRÈS le démarrage du suivant et efface « en cours » de la session : `NowPlayingItem` vide alors que l'app joue. Les cas UNI sont donc jugés sur le journal de l'app, les captures et les comptes, jamais sur ce témoin.
- **Verrouillage** (PAU-03) : celui du simulateur, pas d'un appareil.
- **ZAP-07** : l'attendu suppose une négociation qui échoue ; sur le tuner M3U du banc la négociation d'une chaîne dont la source est coupée RÉUSSIT (le serveur n'interroge pas la source), et c'est le flux qui meurt après l'ouverture. L'app suit alors la règle des pannes (une renégociation, puis « La chaîne ne répond plus ») sur la chaîne visée. **Décision du propriétaire (28/11)** : ce comportement est le bon ; l'attendu de ZAP-07 est réécrit ainsi (le constat fait ce jour le vérifie, le cas passe OK sans nouveau passage) et le refus d'ouverture par le serveur devient ZAP-11, à jouer sur un vrai tuner.
- **SRV-04** : la limite d'âge doit être posée par l'écran Confidentialité et sécurité ; un `defaults write privacy.maxContentAge` sur le domaine standard ne l'a pas armée (essai sur Apple TV : un film PG-13 et la chaîne ont joué ; posée par l'écran, la limite survit à une relance de l'app). Cause de l'échec de la méthode non établie ; pas retenu comme défaut.
- **PAN-05 (iPad)** : l'habillage se masque au bout de 4 s, plus vite que deux touchers successifs de l'outil ; à faire à la main.
- **Écrans morts (UNI-01/02/03/06)** : quand un lecteur est remplacé pendant sa présentation (paire à 50 ms), le journal dit « VLC player closed without its own dismissal path — tearing down », le lecteur n'est jamais libéré et son écran reste affiché sous le nouveau ; à l'arrêt, il réapparaît, noir, sans lecture. Sur iPhone ils s'empilent (un par paire) et ✕ / glisser ne les ferment qu'un par un, puis plus du tout. Seulement sur des « Lire sur… » reçus à 50 ms d'écart : à 0,3 / 0,6 / 1 s et à 8 s, l'écran est propre. La même ligne de journal figure 8 fois dans le journal Apple TV du tour 2, mais l'écran après l'arrêt n'y avait pas été regardé : l'antériorité au tour A n'est pas établie (pas de bissection). Le serveur, lui, reste propre (chaque ouverture a sa fermeture).
- **12.0** : deux `ResourceNotFoundException` sur `live.m3u8` juste après une fermeture (requête de liste en vol), sans effet visible.
- **Programme après un zapping à l'heure pile** (Duo, 09:30:00) : la ligne de programme est restée vide entre 30 s et ~3 min (cache de 60 s de la liste des chaînes) ; jamais un programme terminé affiché.
- **ERR-08** : le flux `e2329f4997b378e64ccf8fa396deb76e_af999c25a00715699361240d4c6c7a53_613ccbf54698d133c19ff402e9674642` (Banc Direct) est resté ouvert après l'arrêt brutal de l'app Apple TV ; avant ce cas, 255 ouvertures / 255 fermetures depuis 07:00Z.
- **Captures** : `.superpowers/sdd/2026-11-27-live-tv-player/shots/recette-<ID>.png`.

### 28/11 — second passage (round 4, correctif des écrans morts)

- **Build** : `110c2ffb` + le correctif du round 4 (non commité) : `PlayerPresentation.dismissPresentations` attend qu'une présentation de lecteur en cours ait abouti avant de fermer la chaîne (`waitsForLandingPlayer`), et le créneau de lecture d'un lien profond est pris (vidé) à la réception, réarmé par la seule requête qui l'emporte (`MainTabView`).
- **Constat du premier passage, conservé** : UNI-01, UNI-02, UNI-03 et UNI-06 étaient KO — après une paire à 50 ms, le lecteur remplacé restait à l'écran, mort, sous le suivant, et réapparaissait au dernier `/Stop` ; sur iPhone ils s'empilaient et ✕ / glisser cessaient d'agir. Cause vue au débogueur : le conteneur de présentation (`UITransitionView`) du lecteur dont la présentation était encore en cours restait dans la fenêtre, hors de toute chaîne, après la fermeture de la chaîne sous lui.
- **Avant « un seul lecteur »** (`4add0f8e`, construit à part) : même course, mais le lecteur orphelin JOUAIT encore — iPhone, 5 paires de chaînes → un lecteur vivant à l'écran après le dernier `/Stop`, que ni `/Stop` ni ✕ n'atteignaient, deux flux laissés ouverts (comptes 2 et 1) ; Apple TV 10 paires : écran propre. Le défaut d'écran n'a donc pas été introduit par `e3882159` : la course existait, `e3882159` a arrêté le lecteur sans retirer son écran.
- **Banc** : les deux consommateurs laissés par ce passage sur `4add0f8e` (Banc Ciné 2, Banc Direct 1) restent comptés côté serveur ; les comptes du second passage sont jugés par retour à ces valeurs.
- **Rejoué** : UNI-01/02/03 (Apple TV), UNI-06 et UNI-07 (iPhone, avec le deck simulé puis sans), UNI-04/05, ZAP-01, ERR-01 ; UNI-08 reste « à jouer sur appareil ». Captures : `recette-<ID>-r4.png`.

