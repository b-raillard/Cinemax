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
| OUV-01 | Ouvrir une chaîne depuis « Chaînes (essai) » sur iPhone | Image en moins de 4 s ; habillage en direct (pastille « EN DIRECT », nom, numéro, programme) ; pas de barre de déplacement, d'horloge, de ±10 s, de vitesse, de chapitres | banc | OK (28/11, troisième passage) : ouvert en 2,6 s (moteur ; commande → ligne d'ouverture 3,5 s) ; pastille, nom, numéro, programme ; ni barre de déplacement, ni horloge, ni ±10 s, ni vitesse, ni chapitres (iPhone, deck simulé) (capture) |
| OUV-02 | Même cas sur Apple TV | Idem ; aucun déplacement possible à la télécommande (gauche / droite ne font que montrer l'habillage) | banc | OK (28/11, troisième passage) : ouvert en 2,4 s ; gauche / droite habillage masqué n'ont fait que le montrer, horloge de la mire continue, aucun `seek-fire` (capture) |
| OUV-03 | Même cas sur iPad | Idem | banc | OK (28/11, troisième passage) : ouvert en 2,4 s ; habillage en direct complet (LIVE, nom, programme), rien d'un film (capture) |
| OUV-04 | Même cas sur Duo, ouvert à plat puis en mode table | Lecture dans les deux postures ; en mode table, titre court (nom, puis « numéro · programme ») | banc | OK (28/11, troisième passage) : à plat ouvert en 2,4 s ; en mode table (demi-ouvert 100°, portrait) la lecture continue, « Banc Direct » / « 1 · Le journal du banc » (captures plat / table) |
| OUV-05 | Ouvrir une chaîne avec « Lecteur natif » activé | La chaîne s'ouvre quand même dans le lecteur VLC | banc | OK (28/11, troisième passage) : « Lecteur natif » activé sur Apple TV → `engine=native, presenter=vlc`, ouvert en 2,3 s ; réglage retiré ensuite |
| OUV-06 | Regarder une chaîne 60 s | Lecture continue, aucune roue d'attente, aucune relance dans le journal | banc | OK (28/11, troisième passage) : 235 s, aucune roue d'attente, aucune relance (deux lignes « PCR  is called … late ») |
| OUV-07 | Ouvrir une chaîne, attendre la fin du programme en cours | Le titre du programme change ; un programme terminé n'est jamais affiché | banc | OK (28/11, troisième passage) : « Mire en direct » → « Le journal du banc » à 14:00, sans réouverture (capture) |
| OUV-08 | Fermer le lecteur | Le compte de consommateurs revient à sa valeur de départ ; exactement une fermeture dans le journal | banc | OK (28/11, troisième passage) : ✕ → une seule fermeture, compte 1 → 0, lecteur libéré |
| OUV-09 | Ouvrir un film après une chaîne | Le film retrouve l'habillage normal (barre, ±10 s) ; ouverture et reprise inchangées | banc | OK (28/11, troisième passage) : film repris à 33 s (sa position gardée), habillage normal (barre, ±10 s, vitesse) (capture) |
| OUV-10 | Écouter le son d'une chaîne | Son présent, synchronisé avec l'image | appareil | à jouer sur appareil |

## 2. Zapping

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| ZAP-01 | Dix « chaîne suivante » espacés (iPhone) | Médiane commande → image sous 3 s ; chaque fermeture précède l'ouverture suivante ; aucune relance | banc | OK (28/11, troisième passage) : médiane 2,28 s (10/10, min 2,10, max 2,34), 11 ouvertures / 11 fermetures alternées, aucune relance |
| ZAP-02 | Même mesure sur Apple TV | Médiane sous 3 s | banc | OK (28/11, troisième passage) : médiane 2,27 s (10/10, min 2,13, max 2,33) |
| ZAP-03 | Cinq « suivante » en 1,5 s | Arrivée sur la cinquième voisine ; un seul flux reste ouvert | banc | OK (28/11, troisième passage) : cinq « suivante » en 1,4 s → arrivée sur Banc Ciné, un seul flux restant ; 6 / 6 après l'arrêt (capture) |
| ZAP-04 | « Suivante » sur la dernière chaîne, « précédente » sur la première | Bouclage : dernière → première et inversement | banc | OK (28/11, troisième passage) : bouclage dans les deux sens (Apple TV) (capture) |
| ZAP-05 | Zapper avec le serveur limité à un flux (`TunerCount = 1`) | Dix zappings réussis ; jamais deux flux ouverts en même temps | banc | OK (28/11, troisième passage) : `TunerCount = 1`, 10/10, médiane 2,26 s, 11 ouvertures / 11 fermetures strictement alternées, aucun conflit ; `TunerCount` remis à 0 |
| ZAP-06 | Apple TV, habillage masqué : haut / bas | Zappe sans montrer l'habillage ; une pastille nomme la chaîne | banc | OK (28/11, troisième passage) : bas / haut zappent habillage masqué, « Ouverture de … » puis la pastille nomme la chaîne (capture) |
| ZAP-07 | Zapper vers une chaîne dont la source est coupée (tuner M3U : le serveur accepte l'ouverture sans interroger la source) | Le flux meurt après l'ouverture : une seule renégociation, puis « La chaîne ne répond plus » sur la chaîne VISÉE ; pas de retour automatique | banc | OK (28/11, troisième passage) : source de Banc Ciné seule coupée : ouverture acceptée, une renégociation (passée par le proxy), puis « La chaîne ne répond plus » sur Banc Ciné, ≈ 30 s après le zapping (deux gardes de 15 s) ; pas de retour ; compte 0 (capture, voir notes) |
| ZAP-08 | Zapper pendant qu'un minuteur de veille court | Le minuteur n'est pas relancé par le zapping | banc | OK (28/11, troisième passage) : minuteur 15 min armé à l'envoi (14:18:32, ouverture 14:18:35), zappings à 14:21:06 et 14:27:30, pause et « Toujours là ? » à 14:33:33 (capture) |
| ZAP-09 | Zapper à la télécommande Siri Remote, pouce posé sur le pavé | Aucun zapping involontaire ; un appui maintenu ne zappe pas en rafale | appareil | à jouer sur appareil |
| ZAP-10 | Zapper sur un vrai tuner à un seul flux | Le tuner accepte la chaîne suivante à chaque fois | tuner | à jouer sur un vrai tuner |
| ZAP-11 | Zapper vers une chaîne dont le serveur REFUSE l'ouverture (tuner occupé ou injoignable) | « Impossible d'ouvrir … », puis retour sur la chaîne précédente, une seule fois | tuner | à jouer sur un vrai tuner |

## 3. Panneau « Chaînes »

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| PAN-01 | Ouvrir le panneau sur iPhone | Liste dans l'ordre de l'app (favoris d'abord), chaîne en cours marquée, programme et avancement ; jamais de feuille vide | banc | OK (28/11, troisième passage) : ordre de l'app (1, 2), chaîne en cours « À l'écran », programme et avancement (iPhone, deck) (capture) |
| PAN-02 | Choisir une autre chaîne dans le panneau | Le panneau se ferme, la chaîne s'ouvre | banc | OK (28/11, troisième passage) : panneau fermé, Banc Ciné ouverte en 2,3 s (Duo, mode table) (capture) |
| PAN-03 | Choisir la chaîne déjà à l'écran | Le panneau se ferme, rien n'est rouvert côté serveur | banc | OK (28/11, troisième passage) : panneau fermé, aucune ligne côté serveur ni dans l'app (Duo, mode table) (capture) |
| PAN-04 | Apple TV : « sélection » habillage masqué | La bande de chaînes apparaît, le focus est sur la chaîne en cours | banc | OK (28/11, troisième passage) : « sélection » habillage masqué → bande de chaînes, focus sur Banc Ciné « À L'ÉCRAN » (capture) |
| PAN-05 | Ouvrir le panneau sur iPad et sur Duo en mode table | Panneau lisible, rien ne déborde | banc | OK (28/11, troisième passage) : Duo en mode table et iPad : panneau lisible, rien ne déborde (captures) ; iPad joué cette fois en touchant l'icône juste après l'ouverture (l'habillage est affiché 4 s), voir notes |
| PAN-06 | Serveur avec des logos de chaînes | Logos affichés ; initiales pour une chaîne sans logo | tuner | à jouer sur un vrai tuner |
| PAN-07 | Parcourir le panneau avec VoiceOver | Le panneau est seul lisible tant qu'il est ouvert ; chaque ligne annonce numéro, nom, programme ; les annonces de zapping ne se coupent pas | appareil | à jouer sur appareil |

## 4. Pause et reprise

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| PAU-01 | Pause 5 s puis lecture | Une fermeture et une ouverture ; reprise au direct (pas d'image déjà vue) en moins de 3 s | banc | OK (28/11, troisième passage) : une fermeture + une ouverture, reprise en 2,25 s ; horloge de la mire 33:12,36 → 33:19,20 pour 8,07 s réelles (au direct, aucune image revue) |
| PAU-02 | Pause 15 s puis lecture | Idem | banc | OK (28/11, troisième passage) : reprise en 2,26 s ; 33:48,84 → 34:09,04 pour 19,3 s réelles |
| PAU-03 | Mettre en pause, verrouiller, réveiller | La chaîne reste en pause ; elle ne repart pas seule | banc | OK (28/11, troisième passage) : iPad verrouillé ~64 s puis réveillé : la chaîne est restée en pause (image figée, serveur « en pause »), aucune réouverture (capture) |
| PAU-04 | Pause pendant une réouverture en cours | La chaîne s'ouvre puis se met en pause | banc | OK (28/11, troisième passage) : pause 0,45 s après le début de la réouverture → la chaîne s'ouvre (2,2 s) puis se met en pause (capture) |
| PAU-05 | Pause 5 s sur un film | Reprise sur place, à la même position | banc | OK (28/11, troisième passage) : pause 6,8 s sur Relais, reprise sur place : 1:14,375 → 1:17,792 trois secondes après |
| PAU-06 | Pause depuis la fenêtre image dans l'image | Reprise correcte ; aucun retour en arrière visible | appareil | à jouer sur appareil |
| PAU-07 | Boutons ±15 s de la fenêtre image dans l'image sur une chaîne | Sans effet | appareil | à jouer sur appareil |

## 5. Coupures et erreurs

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| ERR-01 | Couper la source (`stop.sh`) pendant la lecture | Une seule renégociation, puis l'alerte « La chaîne ne répond plus » en moins de 15 s ; le compte de consommateurs revient à 0 | banc | OK (28/11, troisième passage) : Apple TV ; une renégociation, alerte « La chaîne ne répond plus » 11,3 s après la coupure, compte revenu à 0 (capture) |
| ERR-02 | « Réessayer » après avoir relancé la source | La chaîne rouvre | banc | OK (28/11, troisième passage) : « Réessayer » → chaîne rouverte en 2,3 s (Apple TV) ; la première « sélection » n'a pas atteint l'alerte (voir notes) (capture) |
| ERR-03 | Alerte affichée : envoyer lecture, pause + lecture, chaîne suivante | Rien ne s'ouvre derrière l'alerte, elle reste affichée | banc | OK (28/11, troisième passage) : lecture, pause + lecture → rien ne s'ouvre ; suivante → `notApplicable` ; alerte toujours affichée (Apple TV, joué avant ERR-02) (capture) |
| ERR-04 | Couper la source avec le sélecteur de pistes ouvert | Le sélecteur se ferme, l'alerte est visible | banc | OK (28/11, troisième passage) : sélecteur audio fermé (`dismissing UIAlertController first`), alerte visible 8,6 s après la coupure (iPhone) (capture) |
| ERR-05 | Couper la source pendant une pause | Pas d'alerte, pas de relance ; la prochaine lecture rouvre au direct | banc | OK (28/11, troisième passage) : 40 s en pause source coupée : ni alerte ni relance ; la lecture suivante rouvre (une fermeture + une ouverture) au direct (capture) |
| ERR-06 | 60 s en arrière-plan (autre app devant) | La lecture continue, aucun événement serveur | banc | OK (28/11, troisième passage) : 62 s avec Réglages devant (iPad) : lecture continue (fenêtre image dans l'image du système), aucun événement serveur (captures) |
| ERR-07 | Verrouiller l'appareil 2 min pendant une chaîne, déverrouiller | La chaîne reprend au direct ou reste lisible ; jamais deux flux ouverts | appareil | à jouer sur appareil |
| ERR-08 | Tuer l'app pendant la lecture | Constat seulement : le flux reste ouvert côté serveur (aucun client ne peut le fermer) | banc | OK (28/11, troisième passage) : constat — app Apple TV tuée en lecture, le flux de Banc Direct reste ouvert côté serveur (aucune fermeture 69 s après ; id dans les notes) |

## 6. Flux côté serveur

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| SRV-01 | Trente ouvertures / fermetures enchaînées (zappings compris) | Autant de fermetures que d'ouvertures ; compte final égal au compte de départ | banc | OK (28/11, troisième passage) : Apple TV, une ouverture puis 29 zappings → 30 ouvertures / 30 fermetures strictement alternées, compte final 0, aucune relance (et 152 / 152 sur tout le passage avant ERR-08) |
| SRV-02 | Deux spectateurs sur la même chaîne, l'un zappe | L'autre continue ; comptes 2 → 1 → 0 | banc | OK (28/11, troisième passage) : iPhone + Duo sur Banc Ciné (2), le Duo zappe (1, l'iPhone continue), l'iPhone s'arrête (0) |
| SRV-03 | Rejouer OUV-01, ZAP-01, PAU-01, ERR-01 et SRV-01 contre Jellyfin 12 | Mêmes résultats ; jamais de double décompte | banc | OK (28/11, troisième passage) : iPad sur `jf12-spike` (12.0.0) — OUV-01 ouvert en 2,4 s (commande → ligne 3,2 s) ; ZAP-01 médiane 2,33 s (10/10) ; PAU-01 une fermeture + une ouverture, reprise 2,2 s ; ERR-01 alerte 9,4 s après la coupure, compte 0 ; SRV-01 30 / 30 alternées ; 45 / 45 en tout, jamais de double décompte (captures) |
| SRV-04 | Profil avec limite d'âge : ouvrir une chaîne | Refus avant toute ouverture côté serveur | banc | OK (28/11, troisième passage) : « Jusqu'à 12+ » posée dans Confidentialité et sécurité (iPhone), app relancée (limite toujours cochée) ; Banc Direct envoyée → « Contenu restreint » (capture), aucune négociation, aucune ouverture côté serveur ; limite retirée (« Sans restriction ») |

## 7. Un seul lecteur vivant

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| UNI-01 | Apple TV : deux « Lire sur… » de deux chaînes à 50 ms, arrêt après 8 s (10 paires) | Un seul lecteur, la seconde chaîne ; rien ne joue après l'arrêt ; comptes revenus au départ | banc | OK (28/11, troisième passage) : 10 paires, écran d'accueil propre après l'arrêt final (capture) ; 20 présentés / 20 libérés, aucun « closed without » ; comptes revenus au départ |
| UNI-02 | Apple TV : film puis chaîne à 50 ms (5 paires) | Idem | banc | OK (28/11, troisième passage) : 5 paires, écran propre après l'arrêt (capture), 10 présentés / 10 libérés, comptes revenus au départ |
| UNI-03 | Apple TV : deux films différents à 50 ms (5 paires) | Idem | banc | OK (28/11, troisième passage) : 5 paires, écran propre après l'arrêt (capture), 9 présentés / 9 libérés |
| UNI-04 | Apple TV, « Lecteur natif » : deux fois le même film à 50 ms (5 paires) | Un seul lecteur ; l'arrêt l'arrête ; l'envoi suivant du même film joue | banc | OK (28/11, troisième passage) : 5/5, un seul lecteur natif par paire, `/Stop` appliqué à chaque fois, un arrêt signalé par lecteur (10), écran propre (capture) ; « en cours » vide à 8 s dans 4 paires = l'artefact connu |
| UNI-05 | Apple TV, « Lecteur natif » : envoi d'un film, arrêt à distance, renvoi (3 cycles) | Un arrêt signalé par cycle ; chaque renvoi joue | banc | OK (28/11, troisième passage) : 3 cycles, 3 arrêts signalés, chaque renvoi joue, écran propre ensuite (capture) |
| UNI-06 | iPhone : deux chaînes à 50 ms (5 paires), film puis chaîne (5 paires) | Un seul lecteur à l'écran ; chaque ouverture a sa fermeture | banc | OK (28/11, troisième passage) : iPhone, deck simulé tel que trouvé (non retiré) : 5 paires de chaînes + 5 film puis chaîne, écran d'origine propre après chaque arrêt final (captures), 18 présentés / 18 libérés, aucun écran mort |
| UNI-07 | Lancer une lecture pendant qu'une autre joue déjà à l'écran | L'ancienne se ferme, la nouvelle s'ouvre, sans question « Quitter la séance ? » | banc | OK (28/11, troisième passage) : iPhone (deck) : chaîne → film → chaîne à 8–9 s d'écart, l'ancien fermé et libéré, le nouveau ouvert, aucune question, écran propre après l'arrêt (capture) |
| UNI-08 | iPhone, lecteur natif en image dans l'image, puis nouvelle lecture | La fenêtre image dans l'image n'est pas fermée | appareil | à jouer sur appareil |

## 8. Entrées et réglages

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| ENT-01 | « Lire sur… » d'une chaîne vers l'iPhone | Le lecteur s'ouvre directement, sans fiche ; à la fermeture, retour à l'écran d'origine | banc | OK (28/11, troisième passage) : depuis Recherche, le lecteur s'ouvre directement (« Ouverture de … » à 1 s, aucune fiche) ; ✕ → retour sur Recherche (capture) |
| ENT-02 | Même cas vers l'Apple TV | Idem | banc | OK (28/11, troisième passage) : depuis l'Accueil, le lecteur s'ouvre directement ; arrêt → retour sur l'Accueil (capture) |
| ENT-03 | Commandes à distance pendant une chaîne : pause, lecture, suivante, précédente, déplacement | Pause / lecture / zapping appliqués ; le déplacement est refusé | banc | OK (28/11, troisième passage) : Apple TV : pause, lecture (réouverture au direct), suivante, précédente appliquées ; `Seek` → `notApplicable` |
| ENT-04 | Écran verrouillé et Centre de contrôle pendant une chaîne | Titre de la chaîne, pas de barre de progression ; suivante / précédente zappent | appareil | à jouer sur appareil |
| ENT-05 | Bouton Menu de la télécommande pendant une chaîne | Ferme le panneau s'il est ouvert, sinon le lecteur | appareil | à jouer sur appareil |

## 9. Performance et tenue

| ID | Étapes | Attendu | Moyen | Résultat |
|---|---|---|---|---|
| PER-01 | Première ouverture d'une chaîne (5 mesures) | Médiane sous 4 s | banc | OK (28/11, troisième passage) : 5 premières ouvertures (iPad), 2,2–2,3 s (moteur), commande → ligne d'ouverture médiane 2,97 s |
| PER-02 | Lecture continue 4 min | Aucune roue d'attente, aucune relance | banc | OK (28/11, troisième passage) : 4 min (Apple TV), aucune roue d'attente après l'ouverture, aucune relance ; ≈ 25 images/s, 1 perdue (capture) |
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

### 28/11 — troisième passage (après fusion de main, 9eb95c72)

- **Build** : `9eb95c72` tel quel (arbre propre, hors `_artifacts/`), Debug, iOS puis tvOS, chacun dans son DerivedData neuf ; binaires installés vérifiés (md5 du `.debug.dylib` installé = celui du build, mtime 13:50 / 13:51). La fusion `dbeed8b9` ne touche aucun fichier du lecteur, de la navigation ni de la présentation (playlists, squelette de bibliothèque, alignement des toasts, chaînes, tests).
- **Résultat** : les 50 cas `banc` OK, dont PAN-05 en entier pour la première fois. Rien de cassé par la fusion dans la lecture en direct.
- **Méthode, ce qui change** : journaux de l'app en `--level debug` ; les mesures d'ouverture attendent la ligne « ouvert en » (le reste, des délais fixes comme avant) ; ZAP-08 (15 min) a couru en parallèle de PAN-01/04/05, PAU-01…05, ERR-06, ENT-02/03 sur les autres appareils (comptes jugés par flux, revenus à 0) ; ERR-03 joué avant ERR-02 sur la même alerte ; UNI-06/07 avec le deck simulé tel que trouvé, sans retirer les clés ; `pairs.py` copié avec la recherche de session sans `activeWithinSeconds` (la session de l'iPhone, inactive depuis plus de 120 s, faisait planter le script avant tout envoi) ; mesures de reprise au direct sur l'horloge de la mire.
- **ZAP-07** : la source de Banc Ciné seule coupée (son ffmpeg tué, ses fichiers retirés ; Banc Direct et le serveur HTTP gardés), playlist figée plutôt qu'absente : le flux ouvert ne livre rien, la garde d'ouverture tombe à 15 s, la renégociation passe par le proxy de bouclage (`direct playback failed — proxy is now sticky`, puis `proxied attempt failed too — proxy is no longer sticky`) : le chemin « proxy appris sur échec », noté non joué sur le banc dans les Known gaps, a tourné ici. Alerte ≈ 30 s après le zapping, pas 10 : vraisemblablement la forme de la coupure (rien ne coupe la connexion, seule la garde d'ouverture le voit) — inférence, non comparée à une source absente. Un document de diagnostic a été envoyé à `jf-bench`.
- **PAN-05 (iPad)** : joué en un seul toucher — l'icône « Channels » touchée dès la ligne « ouvert en » (l'habillage reste 4 s après une ouverture), au lieu de « montrer l'habillage » puis toucher.
- **ERR-02, à regarder** : sur Apple TV, la première « sélection » (touche retour du simulateur) envoyée alors que « La chaîne ne répond plus » était affichée n'a pas déclenché « Réessayer » : elle a fait apparaître l'habillage et la bande de chaînes DERRIÈRE l'alerte ; pourtant « Réessayer » était dessiné comme après le retour du focus (même taille, même bleu vif). Après gauche (« Fermer » blanc) puis droite, la sélection suivante a relancé. Vu une fois ; non établi si c'est le simulateur (touche clavier) ou l'app ; rien dans la fusion ne touche cette zone (`presentLiveAlert`, `pressesBegan`).
- **ERR-02, cause établie et corrigée (28/11, après le passage)** : la touche retour du simulateur est un Retour CLAVIER ; l'alerte ne le consomme pas, il remonte au lecteur (`pressesBegan`), qui le prenait pour « sélection, habillage masqué » et montrait l'habillage au lieu de le laisser atteindre « Réessayer » (0/10 avant correctif, 5/5 après). Même cause, télécommande : les flèches montraient l'habillage derrière l'alerte et Menu retirait l'alerte SANS « Fermer », laissant un lecteur noir. Le lecteur laisse maintenant passer tout appui tant qu'un écran est présenté par-dessus lui. La « sélection » d'une vraie télécommande n'était pas touchée. Rejoués après correctif sur Apple TV : ERR-01, ERR-02, ERR-03, « Fermer », Menu sur l'alerte. Non joué : Menu sur « Lecture impossible » ; clavier Bluetooth et Siri Remote sur un vrai appareil.
- **ERR-06** : sur iPad, le simulateur a basculé la chaîne en image dans l'image à la mise en arrière-plan (fenêtre au-dessus de Réglages) ; au retour dans l'app, le lecteur affichait « This video is playing in picture in picture » avec la fenêtre toujours ouverte. Constaté seulement ; ni attribué au système ni à l'app ; le cas ne le juge pas.
- **Témoin « en cours » du serveur** : vide à 8 s dans 10/10 paires de chaînes sur Apple TV (UNI-01) et 4/5 sur iPhone, contre « Banc Direct » / « Relais » dans toutes les paires film. L'artefact connu (le second passage n'a pas donné de chiffre par paire pour UNI-01) ; verdicts tirés du journal de l'app, des captures et des comptes.
- **Serveur 10.11** : 8 `NullReferenceException` sur `GET …/live.m3u8` juste après des zappings (SRV-01) ; des lignes « Error processing request … live.m3u8 » figurent plus de 30 fois dans le journal du conteneur pendant les passages précédents (type d'exception non vérifié pour celles-là) — vraisemblablement pas nouvelle.
- **Réglages changés puis remis** : `TunerCount` 1 → 0 ; `forceNativeAVPlayer` (Apple TV) posé deux fois et retiré ; `sleepTimerDefaultMinutes` 15 (iPhone) retiré ; limite d'âge 12+ (iPhone) remise « Sans restriction » ; iPad passé sur « Banc12 » pour SRV-03 puis revenu sur `jf-bench` ; Duo remis à plat (180°), paysage. Défauts des quatre simulateurs identiques avant / après. Guide non touché (créneaux de 30 min, valides jusqu'au 29/11 07:30Z).
- **ERR-08** : le flux `e2329f4997b378e64ccf8fa396deb76e_af999c25a00715699361240d4c6c7a53_613ccbf54698d133c19ff402e9674642` (Banc Direct) reste ouvert sur `jf-bench` ; avant ce cas, 152 ouvertures / 152 fermetures depuis 12:58Z ; `jf12-spike` : 45 / 45, rien d'ouvert. Flux de test laissés en marche.
- **Captures** : `.superpowers/sdd/2026-11-27-live-tv-player/shots/recette3-<ID>.png` ; rapport complet `.superpowers/sdd/2026-11-27-live-tv-player/recette3-report.md`.
