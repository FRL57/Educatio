# Mettre en route les comptes Educatio (Supabase)

1. **Créer le projet** sur https://supabase.com → *New project*.
   Nom : `educatio`. Région : *West EU (Paris)*. Notez le mot de passe de la base quelque part.
2. **Créer les tables** : *SQL Editor* → *New query* → coller tout le fichier `etape1-comptes.sql` → *Run*.
3. **Adresse du site** : *Authentication* → *URL Configuration*.
   - *Site URL* : l'adresse Vercel de l'appli (ex. `https://educatio-xxxx.vercel.app`).
   - *Redirect URLs* : ajouter la même adresse.
4. **E-mails** : par défaut, Supabase n'envoie des e-mails qu'aux membres de votre équipe Supabase.
   - Pour démarrer : *Authentication* → *Sign In / Providers* → *Email* → désactiver **Confirm email**.
     L'inscription marche alors sans e-mail de confirmation.
   - Pour que « Mot de passe oublié » marche pour tout le monde : brancher un service d'envoi gratuit
     (Brevo, Resend…) dans *Authentication* → *Emails* → *SMTP Settings*.
5. **Donner à Claude** : *Project Settings* → *API Keys* :
   - l'adresse du projet (*Project URL*, `https://….supabase.co`) ;
   - la clé publique **anon / publishable** (jamais la clé `service_role` ou *secret*).

Claude les met dans `supabase.json`, lance `python build.py` et pousse sur GitHub.

## Suppression du compte et confidentialité

- **Activer « Supprimer mon compte »** : *SQL Editor* → *New query* → coller tout le fichier
  `etape4-suppression.sql` → *Run*. Tant que ce n'est pas fait, le bouton affiche
  « La suppression du compte n'est pas encore activée sur le serveur ».
- **Adresse de contact** : dans `educatio.html`, remplir `const CONTACT = '';` avec l'adresse
  e-mail à afficher dans la page Confidentialité, puis `python build.py`.

## Maths (tables, calcul mental, nombres)

- **Enregistrer les séries de calculs en ligne** : *SQL Editor* → *New query* → coller tout le fichier
  `etape5-maths.sql` → *Run*. Tant que ce n'est pas fait, les onglets « Tables × », « Calcul mental » et « Nombres » marchent quand même :
  les records restent sur l'appareil, et « Mon compte » affiche « Pas encore activé sur le serveur ».

## Série de jours, récompense et rappels (étape 6)

**1. La série de jours** (obligatoire, 1 minute)
- *SQL Editor* → *New query* → coller tout `etape6-serie-jours.sql` → *Run*.
- Dès ce moment, la carte « 🔥 série de jours » apparaît dans l'appli, et l'**Espace parent**
  (dans *Mon compte*) permet de choisir le nombre de journées d'affilée, le score moyen à obtenir, la récompense et le code parent.
- *Code parent oublié* : *SQL Editor* →
  `update serie_jours set code_parent = null where user_id = (select id from profils where pseudo = 'LE_PSEUDO');`
  Le prochain enregistrement dans l'Espace parent choisira un nouveau code.

**2. Les rappels** (notifications à 18 h et 20 h 30)
1. *Database* → *Extensions* : activer **pg_cron** et **pg_net**.
2. *Edge Functions* → *Secrets* : ouvrir le fichier `D:\Claude\Educatio-cle-privee-notifications.txt`
   (créé par Claude, hors du dépôt Git) et créer les 3 secrets qu'il contient
   (`VAPID_PUBLIQUE`, `VAPID_PRIVEE`, `VAPID_CONTACT` avec votre adresse e-mail).
   Puis **supprimer ce fichier** : la clé privée n'est utile que dans Supabase.
3. *Edge Functions* → *Deploy a new function* → *Via Editor* : nom **`rappels`**, coller tout
   `supabase/functions/rappels/index.ts`, puis *Deploy*.
   Dans les réglages de la fonction, **désactiver « Verify JWT »** (la fonction vérifie elle-même
   qui l'appelle, et elle ne fait rien en dehors de 18 h et 20 h 30).
4. *SQL Editor* → coller tout `etape6b-rappels-cron.sql` → *Run*.
5. Sur l'iPhone : appli installée sur l'écran d'accueil (iOS 16.4 ou plus), *Mon compte* →
   **Activer les rappels**, puis **M'envoyer un essai** pour vérifier.

## Comptes parent et enfant, séries à faire (étape 7)

**1. La base** (obligatoire, 1 minute)
- *SQL Editor* → *New query* → coller tout `etape7-famille.sql` → *Run*.
  Le fichier peut être relancé sans risque. Tous les comptes existants deviennent des comptes **élève**.

**2. La fonction serveur `comptes`** (pour que le parent crée lui-même le compte de son enfant,
change son mot de passe ou le supprime)
- *Edge Functions* → *Deploy a new function* → *Via Editor* : nom **`comptes`**, coller tout
  `supabase/functions/comptes/index.ts`, puis *Deploy*.
- Dans les réglages de la fonction, **désactiver « Verify JWT »** : la fonction vérifie elle-même
  que l'appel vient d'un compte parent connecté, et n'agit que sur ses propres enfants.
- Aucun secret à ajouter : Supabase fournit lui-même à la fonction ce dont elle a besoin.
- Sans cette fonction, tout le reste marche : le parent lie ses enfants avec un **code famille**.

**3. Lier le compte de votre fils (déjà existant)**
1. Dans l'appli, se déconnecter, puis *Créer un compte* → **Un parent**. Il faut une autre adresse
   e-mail que celle du compte de votre fils (avec Gmail : `prenom+parent@gmail.com` arrive dans la même boîte).
2. Une fois connecté en parent : **Mes enfants** → *Ajouter un enfant* → **Obtenir un code famille**.
3. Sur le compte de votre fils : *Mon compte* → **Mes parents** → saisir le code (valable 24 h, une seule fois).

**Ce que voit le parent** : pour chaque enfant, sa série de jours, ses pourcentages, tout l'historique
des séries avec les erreurs (pour les séries jouées avant l'étape 7, seule la bonne réponse est connue),
ses amis et leur pourcentage de réussite. Il règle sa série de jours (onglet *Réglages*, plus de code parent)
et lui donne des **séries à faire** : matière, réglages, nombre de questions, pourcentage à obtenir,
une fois ou tous les jours, avec une date et un mot facultatifs. L'enfant les voit dans la carte
**📌 À faire** ; chaque série à faire compte aussi pour sa série de jours.
Un compte enfant créé par le parent se connecte avec son **pseudo** et son mot de passe (il n'a pas d'e-mail à lui).
