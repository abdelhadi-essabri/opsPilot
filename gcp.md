# 📘 Carnet GCP — OpsPilot

> Notes de révision construites pas à pas pendant le projet.
> Pour chaque étape : **concept → console → gcloud → vérification → pièges → coût**.

## Sommaire
- [0. Méthode de travail](#0-méthode-de-travail)
- [1. Outillage local](#1-outillage-local)
- [2. Projet GCP et garde-fous](#2-projet-gcp-et-garde-fous)
  - [2a. Authentification](#2a-authentification--deux-logins-deux-usages)
  - [2b. Hiérarchie des ressources](#2b-hiérarchie-des-ressources-gcp)
  - [2c. Créer le projet](#2c-créer-le-projet)
  - [2d. Budget et alertes](#2d-budget-et-alertes)
  - [2e. Région](#2e-choisir-la-région)
  - [2f. Vérifications](#2f-vérifications)
  - [2g. Activer les API](#2g-activer-les-api)
  - [2h. Créer les ADC locales](#2h-créer-les-adc-locales)
- [3. Bootstrap Terraform](#3-bootstrap-terraform)
  - [3a. Le bucket du state Terraform](#3a-le-bucket-du-state-terraform)
  - [3b. Premier code Terraform](#3b-premier-code-terraform--brancher-terraform-sur-le-bucket)
  - [3c. Artifact Registry](#3c-artifact-registry--lentrepôt-des-images-et-des-paquets)
  - [3c-bis. Recréer les dépôts avec Terraform](#3c-bis-recréer-les-dépôts-avec-terraform)
- [Journal des commandes : qui a fait quoi](#journal-des-commandes--qui-a-fait-quoi)
- [Glossaire](#glossaire)
- [Équivalences GCP ↔ Azure ↔ AWS](#équivalences-gcp--azure--aws)
- [Aide-mémoire des commandes](#aide-mémoire-des-commandes)

---

## 0. Méthode de travail

Le cycle pour chaque ressource :
1. **Comprendre** : rôle, coût, sécurité, équivalent Azure/AWS.
2. **Créer dans la console** pour *voir* le service.
3. **Refaire avec `gcloud`** pour l'automatiser.
4. **Coder en Terraform** (à partir de l'étape 3) : l'infra devient reproductible et versionnée.
5. **Vérifier** avec des commandes en lecture seule (`describe`, `list`).

> 💡 **Principe « ClickOps → IaC »** : on comprend d'abord un service à la main, puis on le code.
> En production, **plus aucun changement ne se fait dans la console**. Tout passe par Terraform et la CI,
> sinon on crée de la *dérive* (*drift*) entre le code et la réalité.

**Exception légitime** : le projet, la liaison à la facturation et le budget se créent *en dehors*
du Terraform applicatif. En entreprise, c'est le rôle de la *landing zone* gérée par l'équipe plateforme.

---

## 1. Outillage local

| Outil | Rôle |
|---|---|
| **gcloud** | CLI principale de GCP : authentification, création et inspection des ressources |
| **bq** | CLI BigQuery, installée avec gcloud |
| **gsutil** | Ancienne CLI Cloud Storage, remplacée par `gcloud storage` |
| **Terraform** | Infrastructure as Code, multi-cloud |

Installation sous Windows : `winget install Google.CloudSDK` et `winget install Hashicorp.Terraform`.

Commandes de base :
```bash
gcloud --version          # versions des composants
gcloud components list    # composants installés ou disponibles
gcloud config list        # configuration active (compte, projet, région)
```

⚠️ **Piège Windows : « l'exécution de scripts est désactivée sur ce système »**

Sous Windows, gcloud est livré en **trois lanceurs** dans `google-cloud-sdk\bin` : `gcloud.ps1` (PowerShell),
`gcloud.cmd` (invite de commandes) et `gcloud` (script bash, pour Git Bash). Quand on tape `gcloud` dans
PowerShell, c'est le `.ps1` qui est choisi. Or la **politique d'exécution** de PowerShell (*Execution Policy*)
interdit souvent les scripts `.ps1` sur un poste d'entreprise : c'est l'erreur `PSSecurityException`.

Solutions sans droits administrateur, de la plus simple à la plus intrusive :
1. **Appeler le lanceur `.cmd`**, qui n'est pas soumis à cette politique : `gcloud.cmd auth list`.
2. Utiliser **Git Bash**, ou le `!` de Claude Code, qui passe par le lanceur bash.
3. Autoriser les scripts pour **son seul compte** : `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.
   Cette commande ne demande pas d'être admin, mais elle modifie un réglage de sécurité, et une stratégie de
   groupe (GPO) de l'entreprise peut la bloquer. Mieux vaut demander à l'IT avant.

---

## 2. Projet GCP et garde-fous

### 2a. Authentification : deux logins, deux usages

```bash
gcloud auth login                         # identifiants pour l'outil gcloud lui-même
gcloud auth application-default login     # identifiants pour le CODE (SDK Python, Terraform)
```

| | `gcloud auth login` | `gcloud auth application-default login` |
|---|---|---|
| Utilisé par | les commandes `gcloud`, `bq` | les bibliothèques `google-cloud-*` et le provider Terraform |
| Stocké dans | la config gcloud | `%APPDATA%\gcloud\application_default_credentials.json` |
| Nom du mécanisme | identifiants utilisateur | **ADC**, *Application Default Credentials* |

**Les ADC, une notion clé :** le code ne contient **jamais** d'identifiants. Il demande seulement
« donne-moi les identifiants par défaut de l'environnement ». La bibliothèque les cherche dans cet ordre :
1. la variable d'environnement `GOOGLE_APPLICATION_CREDENTIALS`, qui pointe vers un fichier JSON (à éviter) ;
2. le fichier ADC local, créé par `gcloud auth application-default login`, utilisé en **dev** ;
3. le **serveur de métadonnées** de l'environnement d'exécution (Cloud Run, GCE, GKE), qui fournit
   l'identité du **service account** attaché au service, utilisée en **prod**.

👉 Le même code marche partout sans modification : en local avec ton compte, sur Cloud Run avec
le service account du service.

⚠️ **Pièges**
- Ne jamais créer ni télécharger de **clé JSON de service account**. C'est un secret de longue durée,
  souvent volé. On utilisera la **Workload Identity Federation** pour la CI.
- Le fichier ADC local est un secret : il ne doit jamais être commité (le `.gitignore` le bloque).

---

### 2b. Hiérarchie des ressources GCP

```
Compte de facturation (Billing Account)   ← paie : ici, l'essai gratuit de 300 $
        │ lié à
Organisation  (optionnelle : elle exige un domaine Google Workspace / Cloud Identity)
  └── Dossiers (optionnels : par équipe, par environnement…)
        └── Projet   ← unité d'ISOLATION : IAM, API activées, quotas, facturation
              └── Ressources : buckets, services Cloud Run, datasets BigQuery…
```

- Les droits IAM **sont hérités** de haut en bas : un rôle donné sur le projet vaut pour toutes ses ressources.
- Une bonne pratique : **un projet par environnement** (`opspilot-dev`, `opspilot-prod`). Cela isole
  les droits, les quotas et la facture, et une erreur en dev ne peut pas toucher la prod.

**Les trois identifiants d'un projet**

| Identifiant | Exemple | Modifiable ? | Usage |
|---|---|---|---|
| Nom | `opspilot-dev` | ✅ | affichage |
| **Project ID** | `opspilot-dev-1234` | ❌ **définitif**, unique au monde | dans toutes les commandes et dans Terraform |
| Numéro | `123456789012` | ❌ attribué par Google | certains noms de service accounts, la WIF |

**Équivalences** : un projet GCP correspond à un *Resource Group* (et en partie à une *Subscription*) sur Azure,
et à un *Account* AWS.

Pour lister les comptes de facturation :
```bash
gcloud billing accounts list
# ACCOUNT_ID: 0X0X0X-0X0X0X-0X0X0X   NAME: My Billing Account   OPEN: True
```

---

### 2c. Créer le projet

**🖥️ Console**
1. https://console.cloud.google.com → sélecteur de projet → **Nouveau projet**.
2. Nom : `opspilot-dev`. **Modifier** l'ID : `opspilot-dev-<suffixe>` (6 à 30 caractères, minuscules, chiffres, tirets).
3. Emplacement : « Aucune organisation » → **Créer**.
4. ☰ → **Facturation** : vérifier que le projet est lié au compte d'essai.

**⌨️ gcloud**
```bash
gcloud projects create opspilot-dev-1234 --name="opspilot-dev"
gcloud billing projects link opspilot-dev-1234 --billing-account=0X0X0X-0X0X0X-0X0X0X
gcloud config set project opspilot-dev-1234      # projet par défaut des commandes
```

⚠️ **Pièges**
- Un projet supprimé reste « en attente de suppression » pendant **30 jours** (restaurable), puis il est
  effacé. Son ID ne pourra **jamais** être réutilisé.
- Sans compte de facturation lié, la plupart des API refusent de s'activer.

💰 **Coût** : un projet est gratuit. Seules les ressources qu'il contient sont facturées.

---

### 2d. Budget et alertes

À créer **avant toute autre ressource**.

**🖥️ Console** : ☰ → **Facturation** → **Budgets et alertes** → **Créer un budget**
- Nom : `opspilot-dev-budget`
- Champ d'application : le projet `opspilot-dev-xxxx`
- Montant : **20 € / mois**. Le coût visé est inférieur à 5 € : toute alerte signale une anomalie.
- Seuils : **25 %, 50 %, 90 %, 100 % du réel** et **100 % du prévisionnel**.
  - *Réel* : ce qui a déjà été dépensé.
  - *Prévisionnel* : la projection de fin de mois selon la tendance. Elle prévient **avant** le dépassement.
- Notifications : e-mail aux administrateurs de facturation.

**⌨️ gcloud** (nécessite l'API `billingbudgets.googleapis.com`)
```bash
gcloud billing budgets create \
  --billing-account=0X0X0X-0X0X0X-0X0X0X \
  --display-name="opspilot-dev-budget" \
  --budget-amount=20EUR \
  --filter-projects=projects/opspilot-dev-1234 \
  --threshold-rule=percent=0.25 \
  --threshold-rule=percent=0.5 \
  --threshold-rule=percent=0.9 \
  --threshold-rule=percent=1.0 \
  --threshold-rule=percent=1.0,basis=forecasted-spend
```

⚠️ **Point essentiel : un budget n'arrête PAS la dépense, il ALERTE seulement.**
- Pour couper automatiquement : budget → **Pub/Sub** → fonction qui **désactive la facturation**
  du projet. C'est radical, car tout s'arrête.
- Pendant l'essai gratuit, tu es protégé : rien n'est facturé au-delà des 300 $ tant que tu ne passes pas
  manuellement à un compte payant.
- Les données de facturation arrivent avec **plusieurs heures de retard** : un budget ne protège pas
  d'un pic soudain.

**Équivalences** : *Cost Management budgets* sur Azure, *AWS Budgets* sur AWS.

---

### 2e. Choisir la région

Choix retenu : **`europe-west1` (Belgique)**.

| Région | Avantages | Inconvénients |
|---|---|---|
| `europe-west1` (Belgique) | l'une des moins chères d'Europe ; Gemini, Vertex AI, Cloud Run et BigQuery disponibles | — |
| `europe-west9` (Paris) | données en France | plus chère ; certains services Vertex AI y arrivent plus tard |

Ces commandes enregistrent seulement des valeurs par défaut locales, elles ne créent rien :
```bash
gcloud config set run/region europe-west1
gcloud config set compute/region europe-west1
```

**Où trouver la région ?**

⚠️ **Un projet GCP n'a PAS de région.** La région se choisit **ressource par ressource**, au moment de la
création. C'est une différence avec Azure, où le Resource Group a une localisation.

| Question | Comment répondre |
|---|---|
| Quelle est ma région par défaut ? | `gcloud config get run/region` ou `gcloud config list` (`(unset)` = non définie) |
| Quelles régions existent ? | Doc : https://cloud.google.com/about/locations (carte + services par région) |
| Gemini / Vertex AI est-il dispo dans ma région ? | https://cloud.google.com/vertex-ai/generative-ai/docs/learn/locations |
| Régions Cloud Run | `gcloud run regions list` (API Cloud Run activée requise) |
| Région d'une ressource existante | colonne « Emplacement » de la console, ou `describe`, par ex. `gcloud storage buckets describe gs://<bucket> --format="value(location)"` |

**Dans la console**, aucun réglage « région » n'existe au niveau du projet :
- **À la création** : chaque formulaire la demande. Exemples : Cloud Storage → *Créer un bucket* → « Emplacement »
  → *Region* ; Cloud Run → liste **Région** ; BigQuery → *Créer un ensemble de données* → **Type d'emplacement** ;
  Vertex AI → sélecteur de région en haut de page.
- **Après la création** : colonne **« Emplacement » / « Région »** dans chaque liste de ressources.
- **Compute Engine → Paramètres** : région et zone par défaut, **pour les VM uniquement**. Ce réglage exige l'API Compute
  (et donc le VPC « default ») : inutile pour nous.

⚠️ `gcloud config set run/region` est une valeur **locale à ton terminal** : la console ne la connaît pas.

💡 En entreprise, les régions autorisées sont imposées par une **Organization Policy**
(*Resource Location Restriction*, par ex. « UE uniquement » pour le RGPD). Il faut une organisation pour ça.

⚠️ Évite `gcloud compute regions list` sur un projet neuf : elle propose d'activer l'API Compute Engine,
qui crée automatiquement un **réseau VPC « default »** dont on n'a pas besoin (et qui élargit la surface d'attaque).

**Notions à connaître**
- **Région** (`europe-west1`) et **zone** (`europe-west1-b`) : une région contient au moins 3 zones,
  qui sont des datacenters isolés.
- Ressources **régionales** (Cloud Run, buckets régionaux), **zonales** (VM) ou **multi-régionales**
  (bucket `EU`, dataset BigQuery `EU`).
- Garder les ressources qui communiquent **dans la même région** : moins de latence et pas de frais de
  transfert entre régions.

---

### 2f. Vérifications

```bash
gcloud config list                                       # compte, projet, régions par défaut
gcloud projects describe <PROJECT_ID>                    # lifecycleState: ACTIVE
gcloud billing projects describe <PROJECT_ID>            # billingEnabled: true
gcloud billing budgets list --billing-account=<ID>       # le budget et ses seuils
```

⚠️ `gcloud billing budgets list` exige que l'API `billingbudgets.googleapis.com` soit activée dans un
projet, qui sert de **projet de quota** : `--billing-project=<PROJECT_ID>`. Sinon, l'erreur `SERVICE_DISABLED`
apparaît. La console, elle, affiche les budgets sans cette condition.

---

### 2g. Activer les API

**Concept** : sur GCP, chaque service (Cloud Run, Artifact Registry, IAM…) est une **API** qu'il faut
**activer projet par projet** avant de l'utiliser. Un projet neuf n'en active qu'une poignée par défaut
(BigQuery, Logging, Monitoring, Storage…).

**Principe** : activer **seulement ce qui sert**, au moment où ça sert. Chaque API active élargit la
surface d'attaque et peut créer des ressources cachées : l'API Compute crée par exemple le VPC « default ».

**🐔🥚 Pourquoi à la main et pas en Terraform ?** Terraform peut activer des API
(`google_project_service`), mais il a lui-même besoin de quelques API pour fonctionner. On active donc
à la main le **socle minimal** de l'étape 3. Les API suivantes (Cloud Run, Vertex AI…) seront déclarées
dans Terraform.

**Les API du Sprint 0**

| API | Rôle | Sert à |
|---|---|---|
| `cloudresourcemanager.googleapis.com` | lire et modifier le projet et sa politique IAM | Terraform (`google_project_iam_*`) |
| `iam.googleapis.com` | service accounts, rôles, pools WIF | service account *deployer*, WIF |
| `iamcredentials.googleapis.com` | jetons courts d'un service account (impersonation) | la CI qui agit « en tant que » *deployer* |
| `sts.googleapis.com` | *Security Token Service* : échange un jeton externe (OIDC GitHub) contre un jeton Google | WIF |
| `artifactregistry.googleapis.com` | registres d'images Docker et de paquets Python | images des services |
| `storage.googleapis.com` | Cloud Storage | bucket du state Terraform (**déjà active**) |

**🔗 Comment ces API s'enchaînent : le trajet d'un déploiement par la CI**

Le but du Sprint 0 : **GitHub Actions déploie sur GCP sans aucune clé ni mot de passe stocké.**

```
GitHub Actions                 GCP
──────────────                 ───
1. "Je suis le repo X,     →  sts.googleapis.com
   voici mon jeton OIDC"       vérifie le jeton GitHub (règles WIF dans iam.googleapis.com)
                               et rend un jeton Google temporaire
2. "Je veux agir en tant   →  iamcredentials.googleapis.com
   que le SA deployer"         fournit un jeton court (environ 1 h) du service account deployer
3. "Je pousse mon image    →  artifactregistry.googleapis.com
   Docker"                     stocke l'image, que Cloud Run ira chercher
```

**Une image par API pour retenir**
- **`iam`**, l'**annuaire** : qui existe (service accounts, pools WIF) et qui a le droit de faire quoi (rôles).
- **`sts`**, le **bureau de change** : il convertit un jeton émis par GitHub, que Google ne reconnaît pas par
  défaut, en jeton Google. C'est le cœur de la WIF.
- **`iamcredentials`**, le **badge visiteur** : il permet d'emprunter l'identité d'un service account le temps
  d'une action (*impersonation*). C'est ce qui remplace les **clés JSON**, cause n°1 des compromissions cloud
  quand elles fuient dans un repo.
- **`artifactregistry`**, l'**entrepôt** : il stocke les images Docker (et les paquets Python) des services.
- **`cloudresourcemanager`**, le **gestionnaire du projet** : il permet de lire le projet et de modifier sa
  politique IAM. Terraform en a besoin pour attribuer des rôles.
- **`storage`** (déjà active), le **coffre** : il accueillera le **state Terraform** (le fichier où Terraform note
  ce qu'il a créé).

**🎯 À retenir pour un entretien** : « Activer une API, c'est ouvrir une porte, sans rien créer. J'active le
minimum, au moment où j'en ai besoin, et je déclare ensuite les API dans Terraform pour qu'elles soient tracées
dans le code. »

**🖥️ Console** : ☰ → **API et services** → **Bibliothèque** → rechercher l'API → **Activer**.
Pour la liste des API actives : **API et services** → **API et services activés**.

**⌨️ gcloud** (une seule commande pour plusieurs API ; compter 1 à 2 minutes)
```bash
gcloud services enable \
  cloudresourcemanager.googleapis.com \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  sts.googleapis.com \
  artifactregistry.googleapis.com
```

**✅ Vérification**
```bash
gcloud services list --enabled \
  --filter="config.name=(iam.googleapis.com OR iamcredentials.googleapis.com OR sts.googleapis.com OR artifactregistry.googleapis.com OR cloudresourcemanager.googleapis.com)" \
  --format="value(config.name)"
```
Résultat attendu : les 5 noms d'API, un par ligne.

⚠️ Il faut filtrer sur le **nom exact** (`=`). L'ancienne forme `config.name:iam` (correspondance partielle) affiche
un avertissement : gcloud va l'abandonner.

**Le service agent n'apparaît pas tout de suite** : celui d'Artifact Registry n'est créé qu'à la **première
utilisation** de l'API (création d'un dépôt). Juste après l'activation, il est donc normal de ne pas le voir dans l'IAM.

⚠️ **Pièges**
- **Désactiver** une API peut **supprimer** les ressources qui en dépendent. Il faut toujours vérifier avant.
- L'activation se propage en **quelques minutes** : une commande lancée juste après peut encore répondre `SERVICE_DISABLED`.
- Certaines API créent un **agent de service** (*service agent*), un service account géré par Google, par ex.
  `service-<NUMÉRO>@gcp-sa-artifactregistry.iam.gserviceaccount.com`. C'est normal, il ne faut pas le supprimer.
- Quand gcloud demande `Would you like to enable and retry? (y/N)`, répondre `y` active l'API.
  Il faut le faire en connaissance de cause.

💰 **Coût** : activer une API est **gratuit**. Seule l'utilisation est facturée.

**Équivalences** : sur Azure, c'est l'**enregistrement d'un Resource Provider** (`az provider register
--namespace Microsoft.ContainerRegistry`). Sur AWS, il n'y a pas d'équivalent : les services sont disponibles d'office.

---

### 2h. Créer les ADC locales

**Concept** (rappel de [2a](#2a-authentification--deux-logins-deux-usages)) : `gcloud auth login` donne des
identifiants à l'**outil gcloud**. Les **ADC** donnent des identifiants au **code** : Terraform, SDK Python.
Ce sont **deux jeux d'identifiants séparés**, même s'ils appartiennent au même compte Google.

**À quoi ça sert dans OpsPilot**
- **Terraform** (étape 3) : le provider `google` cherche ses identifiants via les ADC. Sans elles,
  `terraform plan` échoue avec `could not find default credentials`.
- **Le code Python** (Sprint 1+) : `google.cloud.storage.Client()` trouve tout seul les identifiants, sans
  aucun secret dans le code.

**🔍 Anatomie de la commande**

| Morceau | Sens |
|---|---|
| `gcloud` | la CLI Google Cloud |
| `auth` | le groupe de commandes qui gère les **identifiants** |
| `application-default` | la cible : les identifiants **par défaut des applications** (les ADC), et non ceux de gcloud |
| `login` | l'action : se connecter, par un flux **OAuth 2.0** dans le navigateur |

Les commandes vont **par paires** :

| Pour gcloud lui-même | Pour le code (ADC) |
|---|---|
| `gcloud auth login` | `gcloud auth application-default login` |
| `gcloud auth revoke` | `gcloud auth application-default revoke` |
| `gcloud auth print-access-token` | `gcloud auth application-default print-access-token` |

**Pourquoi « application-default » ?** Les bibliothèques Google appellent une fonction qui veut dire
« donne-moi les identifiants par défaut » (`google.auth.default()` en Python). Le mot *default* signifie
qu'**aucun identifiant n'est écrit dans le code** : l'application prend ce que l'environnement fournit.
La commande sert à remplir cet emplacement par défaut **sur ton PC**.

**Le flux OAuth, étape par étape**
1. gcloud ouvre une page Google dans le navigateur.
2. Tu choisis ton compte. Google affiche ce que l'application demande : le scope `cloud-platform`, c'est-à-dire
   l'accès aux API Google Cloud **avec tes droits IAM**, ni plus ni moins.
3. Tu acceptes. Google renvoie à gcloud un **refresh token**.
4. gcloud l'écrit dans le fichier ADC. Ton mot de passe ne quitte jamais la page Google.

**🔗 Le trajet**
```
gcloud auth application-default login
   → ouvre le navigateur → tu te connectes et acceptes
   → écrit %APPDATA%\gcloud\application_default_credentials.json
        (contient un refresh token : un secret)
Terraform / SDK Python
   → lit ce fichier → l'échange contre un jeton d'accès d'environ 1 h → appelle les API GCP
```

**Le projet de quota** : avec des identifiants **utilisateur**, Google doit savoir à quel projet **imputer**
les appels d'API (quotas, et facturation pour certaines API). La commande l'enregistre dans le fichier ADC,
en principe à partir du projet gcloud courant. Sans projet de quota, certaines API répondent
`SERVICE_DISABLED` ou affichent un avertissement « quota project ».

**🖥️ Console** : rien à faire. C'est une opération purement locale.

**⌨️ gcloud** (ouvre le navigateur : à lancer **soi-même** avec `!` dans Claude Code)
```bash
gcloud auth application-default login
# si le projet de quota n'a pas été défini automatiquement :
gcloud auth application-default set-quota-project <PROJECT_ID>
```

**✅ Vérification** (sans afficher le secret)
```bash
gcloud auth application-default print-access-token > /dev/null && echo "ADC OK"
```
Il ne faut **pas** afficher le contenu du fichier JSON : il contient le refresh token.

⚠️ **Pièges**
- **Cloud Shell ou terminal local ?** Il faut lancer la commande sur **la machine où tournera le code**,
  donc le **PC local**. **Cloud Shell** (l'icône `>_` de la console) est une petite VM temporaire chez Google,
  avec son propre disque et une identité déjà fournie. Des ADC créées là-bas restent sur cette VM : Terraform,
  qui tourne sur le PC, ne les verrait jamais.
- **Case de consentement non cochée** : la page Google affiche des **cases à cocher**, une par permission
  (consentement granulaire). Si la case de l'accès Google Cloud (« voir, modifier, configurer et supprimer vos
  données Google Cloud », scope `cloud-platform`) n'est pas cochée, la commande échoue avec
  `cloud-platform scope is required but not consented`, et **aucun fichier n'est créé**. Il faut relancer la
  commande et **cocher la case** avant de cliquer sur Continuer.
- **Lire le journal en cas d'échec** : gcloud écrit chaque exécution dans
  `%APPDATA%\gcloud\logs\<date>\<heure>.log`. C'est là qu'on trouve la vraie cause quand le terminal est peu clair.
- **Confusion des deux logins** : « gcloud marche mais Terraform dit qu'il ne trouve pas d'identifiants ».
  C'est presque toujours que les ADC n'ont pas été créées.
- **Changement de compte** : `gcloud config set account` ne change **pas** les ADC. Il faut refaire
  `application-default login`.
- Le fichier est **hors du repo** (dans le profil Windows). Il ne doit jamais être copié dans le projet ni partagé.
- Pour tout révoquer : `gcloud auth application-default revoke`.
- **Plus tard** : Terraform pourra **emprunter l'identité** du service account *deployer* au lieu d'utiliser
  ton compte propriétaire, qui a tous les droits. C'est le principe du **moindre privilège**, y compris en local.

💰 **Coût** : gratuit.

**🎯 À retenir pour un entretien** : « En local, le code utilise mes ADC ; sur Cloud Run, le service account
attaché via le serveur de métadonnées ; en CI, la Workload Identity Federation. Le même code tourne partout,
et aucune clé longue durée n'existe nulle part. »

**Équivalences** : sur Azure, `az login` puis `DefaultAzureCredential`, qui réutilise la session Azure CLI.
Sur AWS, `aws sso login` (ou `aws configure`), lu par la *default credential provider chain* (`~/.aws/`).

---

## 3. Bootstrap Terraform

**Objectif de l'étape 3** : mettre en place le socle que Terraform gérera ensuite. Ce socle comprend un endroit
sûr pour le state, les registres d'images, et l'identité de la CI (WIF et service account *deployer*).

**Que veut dire « bootstrap » ?** L'expression vient de *pull oneself up by one's bootstraps* : se soulever en
tirant sur les languettes de ses propres bottes. En informatique, c'est **le démarrage d'un système qui a besoin
de lui-même pour fonctionner**. Le PC fait la même chose au « boot » : un petit programme charge le système, qui
prend ensuite le relais.

Pour Terraform, le paradoxe est le suivant : Terraform doit gérer **toute** l'infra, mais il a besoin de
quelques éléments **avant** de pouvoir tourner :
- un **bucket** pour stocker son state ;
- des **identifiants** pour appeler GCP (les ADC en local, la WIF en CI) ;
- les **API** qu'il appelle (activées en 2g).

Le **bootstrap**, c'est cette phase de démarrage : on crée à la main le strict minimum, puis Terraform prend le
relais pour **tout le reste**.

**🗺️ Le plan de l'étape 3**

| Sous-étape | Qui crée | Quoi | Pourquoi |
|---|---|---|---|
| **3a** | toi, à la main | bucket du state | Terraform en a besoin pour démarrer 🐔🥚 |
| **3b** | toi, tu écris le code, guidé et relu par Claude | code `infra/terraform/envs/dev` : provider, backend `gcs`, `terraform init` | brancher Terraform sur le bucket |
| **3c** | toi, via `terraform apply` | dépôts **Artifact Registry** (Docker + Python) | premières ressources gérées « as code » |
| **3d** | toi, via `terraform apply` | **service account *deployer*** + rôles minimaux | l'identité que la CI utilisera |
| **3e** | toi, via `terraform apply` | **Workload Identity Federation** (pool + provider GitHub) | la CI s'authentifie sans clé |

À partir de 3b, **plus rien ne se crée à la main** : chaque ressource est décrite dans le code, relue, puis
appliquée. On peut la reproduire (pour `prod` par exemple) et retrouver son historique dans Git.

### 3a. Le bucket du state Terraform

#### Qu'est-ce que le state ?

Terraform fonctionne en comparant **trois choses** :

```
  Code (.tf)              State (terraform.tfstate)          Réalité (GCP)
  « ce que je veux »      « ce que j'ai créé et ses IDs »    « ce qui existe vraiment »
        └───────────────────────┬──────────────────────────────────┘
                        terraform plan
           = différence → liste des créations, modifications, suppressions
```

Le **state** est un fichier JSON qui sert de **mémoire** à Terraform. Il fait le lien entre chaque bloc
du code (`google_storage_bucket.images`) et la vraie ressource dans GCP (son ID). Sans state, Terraform ne sait
pas ce qu'il a déjà créé : il essaierait de tout recréer, ou ne saurait pas quoi supprimer.

#### Pourquoi le stocker dans un bucket, et pas sur le PC ?

| Problème si le state est local | Ce que le bucket apporte |
|---|---|
| Le PC tombe en panne ou le fichier est effacé : Terraform « oublie » toute l'infra | stockage durable chez Google, avec **versioning** pour revenir en arrière |
| La CI (GitHub Actions) ne voit pas le fichier du PC | tout le monde lit **le même** state |
| Deux `terraform apply` en même temps corrompent le state | **verrou** (*lock*) : le backend GCS crée un objet `.tflock` pendant l'apply, et le second attend ou échoue |
| Le state contient parfois des **secrets en clair** (mots de passe générés, clés) | bucket **privé**, accès contrôlé par IAM, jamais dans Git |

Dans Terraform, l'endroit où vit le state s'appelle le **backend**. Ici, ce sera le backend `gcs`.

#### 🐔🥚 Pourquoi créer ce bucket à la main ?

Terraform a besoin du bucket **pour démarrer**, puisqu'il y lit son state. Il ne peut donc pas le créer
lui-même dans la même configuration. Le bucket de state est la **seule ressource créée à la main**, avec les
options de sécurité ci-dessous, et documentée ici. (Variante possible plus tard : l'importer dans une config
Terraform séparée, dite « bootstrap ».)

#### 🗂️ Un bucket, c'est comme un dossier sur mon PC ?

**Oui pour l'intuition, non pour le fonctionnement.** L'image la plus juste n'est pas un dossier, mais un
**disque** (comme `D:\`) : c'est au niveau du bucket qu'on choisit l'emplacement, la sécurité et les options. À
l'intérieur, on range des **objets** (des fichiers).

| | Dossier sur le PC | Bucket Cloud Storage |
|---|---|---|
| **Nom** | unique dans son dossier parent | **unique au monde**, tous clients GCP confondus |
| **Sous-dossiers** | vrais dossiers | **illusion** : `logs/2026/a.txt` est un seul nom contenant des `/` (sauf HNS) |
| **Modifier un fichier** | on l'ouvre et on change une ligne | **impossible** : un objet est **immuable**, on le remplace en entier (d'où l'intérêt du versioning) |
| **Accès** | explorateur de fichiers, chemin `C:\...` | **API HTTP** (`gcloud storage`, SDK, console) : `gs://bucket/objet` |
| **Droits** | droits Windows sur le dossier | **IAM** au niveau du bucket (UBLA) |
| **Taille** | limitée par le disque | **illimitée** ; on paie au Go stocké |
| **Réglages propres** | quasiment aucun | emplacement, classe, versioning, cycle de vie, soft delete, chiffrement |
| **Durabilité** | perdue si le disque meurt | données **répliquées** sur plusieurs zones (durabilité « onze 9 » : 99,999999999 %) |

**🎯 À retenir** : un bucket est un **conteneur d'objets** accessible par **API**. Il est plat et ses objets ne
se modifient pas en place. C'est du **stockage objet**, une des trois familles ci-dessous.

#### 🧱 Les 3 familles de stockage cloud

**1. Stockage objet : la consigne de gare** (GCP : **Cloud Storage**)

On dépose un sac et on reçoit un ticket, qui joue le rôle du nom de l'objet. On ne peut pas modifier le sac
pendant qu'il est à la consigne : pour changer son contenu, on le **reprend en entier** et on en **redépose un
nouveau**. La consigne est immense, et on paie au volume.
- **Comment on y accède** : par **API HTTP**, avec `PUT` pour déposer et `GET` pour récupérer, depuis n'importe où sur Internet.
- **Exemples du quotidien** : les photos d'Instagram, les vidéos de Netflix, les sauvegardes, les archives de logs.
- **Dans OpsPilot** : le **state Terraform**, les **données brutes** ingérées (CSV, JSON, Parquet) avant
  BigQuery, les **modèles ML** entraînés, et éventuellement les **documents** de la base de connaissances de l'agent.
- **Forces** : illimité, très durable, très bon marché (environ 0,02 $ par Go et par mois), accessible de partout.
- **Limites** : pas de modification en place, pas de vrais dossiers, latence de quelques dizaines de ms par requête.

**2. Stockage fichier : le lecteur réseau de l'entreprise** (GCP : **Filestore**)

C'est le `S:\Partage` du bureau : plusieurs ordinateurs voient **le même dossier en même temps**, avec de vrais
sous-dossiers. On ouvre un fichier, on modifie une ligne, et les autres voient la modification.
- **Comment on y accède** : on **monte** le partage comme un dossier local, via le protocole **NFS** (ou SMB sous Windows),
  puis on utilise des chemins classiques (`/mnt/partage/rapport.docx`).
- **Exemples** : une vieille application qui exige un chemin de fichiers, plusieurs serveurs web qui partagent
  les images uploadées d'un site WordPress, des fichiers de calcul scientifique ou de rendu 3D.
- **Dans OpsPilot** : **non utilisé**. Nos services sont conçus pour le cloud et passent par des API.
- **Forces** : compatible avec toutes les applications « classiques », partage entre machines, modification en place.
- **Limites** : **cher**. Filestore impose une taille minimale (1 Tio en offre de base), soit environ **200 $ par mois
  au minimum**. Il est aussi rattaché à un réseau VPC.

**3. Stockage bloc : le disque dur branché dans la machine** (GCP : **Persistent Disk / Hyperdisk**)

C'est un **disque brut**, comme un SSD neuf : il ne connaît ni fichiers ni dossiers, seulement des **blocs** numérotés.
C'est le système d'exploitation de la VM qui le **formate** (ext4, NTFS) et y crée des fichiers.
- **Comment on y accède** : il est **attaché à une VM**, en général une seule à la fois, et apparaît comme un disque local (`/dev/sdb`, `D:\`).
- **Exemples** : le disque système d'une VM, les fichiers de données d'une base PostgreSQL installée sur une VM.
  Cloud SQL utilise aussi des disques bloc, mais Google les gère pour toi.
- **Dans OpsPilot** : **pas directement**. Cloud Run est *serverless* : pas de VM, donc pas de disque à gérer.
  Firestore et BigQuery gèrent leur propre stockage.
- **Forces** : **latence très faible** (sous la milliseconde), idéal pour les bases de données et les écritures fréquentes.
- **Limites** : lié à une VM et à une zone, taille réservée à l'avance et payée même si vide
  (environ 0,04 $ par Go et par mois en HDD standard, environ 0,17 $ en SSD).

**📊 Comparatif**

| | Objet | Fichier | Bloc |
|---|---|---|---|
| **Image** | consigne de gare | lecteur réseau partagé | disque dur interne |
| **Service GCP** | Cloud Storage | Filestore | Persistent Disk / Hyperdisk |
| **Unité** | objet (fichier + métadonnées) | fichier dans des dossiers | bloc brut |
| **Accès** | API HTTP | montage NFS / SMB | attaché à une VM |
| **Modification en place** | ❌ remplacement entier | ✅ | ✅ |
| **Partage entre machines** | ✅ tout le monde, par API | ✅ plusieurs VM montées | ⚠️ une VM en général |
| **Performance** | débit élevé, latence en ms | moyenne | latence très faible |
| **Taille** | illimitée | provisionnée (min. 1 Tio) | provisionnée |
| **Prix indicatif** | ~0,02 $/Go/mois | ~0,20 $/Go/mois | ~0,04 à 0,17 $/Go/mois |
| **Azure** | Blob Storage | Azure Files | Managed Disks |
| **AWS** | S3 | EFS | EBS |

**🧭 Comment choisir ?**
1. Les données sont-elles écrites une fois puis lues, et accessibles par API ? → **objet** (90 % des cas en cloud natif).
2. Une application existante exige un **chemin de fichiers partagé** entre plusieurs machines ? → **fichier**.
3. Une **VM** ou une base de données autogérée a besoin d'un **disque rapide** ? → **bloc**.

**🔗 Lien avec Cloud Run** : le disque d'un conteneur Cloud Run est **en mémoire et éphémère**. Il disparaît
quand l'instance s'arrête. C'est pour ça que les services doivent être **stateless** : tout ce qui doit durer va
dans Cloud Storage, Firestore ou BigQuery. (Cloud Run peut aussi **monter un bucket** comme un dossier via
*Cloud Storage FUSE*, mais ça reste du stockage objet, avec ses limites.)

**🎯 À retenir pour un entretien** : « Objet pour les données et les artefacts (state, modèles, data lake), bloc
pour les disques de VM et les bases autogérées, fichier seulement quand une application a besoin d'un partage
POSIX. En cloud natif, on privilégie l'objet avec des services managés, et on garde les conteneurs stateless. »

#### Les options du bucket, une par une

| Option | Valeur | Pourquoi |
|---|---|---|
| **Nom** | `opspilot-dev-518111-tfstate` | Les noms de buckets sont **uniques au monde**, tous clients GCP confondus : on préfixe par l'ID du projet. Un nom ne se change pas après coup. |
| **Emplacement** | région `europe-west1` | Même région que le reste. Un bucket **régional** est moins cher qu'un multi-régional. L'emplacement ne se change pas non plus. |
| **Classe de stockage** | `STANDARD` | Le state est lu à chaque `plan`. Les classes « froides » (Nearline, Coldline, Archive) facturent chaque lecture et imposent une durée minimale de stockage. |
| **Accès uniforme** (*Uniform bucket-level access*, UBLA) | activé | Les droits se gèrent **uniquement par IAM**, au niveau du bucket. Les **ACL** par objet, ancien système source d'erreurs, sont désactivées. |
| **Blocage de l'accès public** (*Public access prevention*, PAP) | appliqué (*enforced*) | Même par erreur, personne ne pourra rendre le bucket public (`allUsers`). C'est un **garde-fou**, en plus de l'IAM. |
| **Gestion des versions** (*Object versioning*) | activée | Chaque écriture du state garde l'ancienne version : on peut restaurer un state corrompu. |
| **Suppression réversible** (*Soft delete*) | 7 jours (défaut) | Un objet supprimé reste récupérable 7 jours. C'est une protection complémentaire du versioning. |
| **Chiffrement** | clé gérée par Google (défaut) | Toutes les données GCS sont chiffrées au repos. Une clé gérée par soi (CMEK, via Cloud KMS) est inutile ici. |

#### 🖥️ Console

☰ → **Cloud Storage** → **Buckets** → **Créer**, puis :
1. **Nom** : `opspilot-dev-518111-tfstate`.
2. **Emplacement** : type **Region**, puis `europe-west1 (Belgique)`.
3. **Optimiser le stockage pour les charges de travail utilisant beaucoup de données** : **ne rien cocher**
   (voir l'encadré ci-dessous).
4. **Classe de stockage** : **Standard**. Ne pas choisir *Autoclass*.
5. **Contrôle des accès** : cocher **« Appliquer la protection contre l'accès public sur ce bucket »**, puis choisir
   **Uniforme**.
6. **Protection des données** : laisser la **suppression réversible** par défaut (7 jours) et cocher
   **Gestion des versions des objets**.
7. **Créer**. Si la console demande confirmation pour la protection contre l'accès public, confirmer.

> **📦 L'option « Optimiser le stockage pour les charges de travail utilisant beaucoup de données »**
>
> Cette section propose l'**espace de noms hiérarchique** (*Hierarchical namespace*, HNS).
> - **Par défaut**, un bucket est **plat** : les « dossiers » n'existent pas vraiment. `logs/2026/a.txt` est un seul
>   nom d'objet qui contient des `/`. Renommer un « dossier » oblige donc à copier puis supprimer chaque objet.
> - **Avec HNS**, les dossiers sont de **vrais dossiers**, comme sur un disque. Renommer ou déplacer un dossier est
>   instantané (atomique), et le débit est meilleur pour les gros traitements de données.
> - **Pour qui ?** Les **data lakes**, Spark ou Hadoop, et l'entraînement d'IA sur des millions de fichiers.
>
> **Pour le state : ne pas l'activer.**
> 1. Un bucket HNS **ne supporte pas le versioning des objets**, or c'est notre filet de sécurité pour le state.
> 2. Le state, c'est quelques fichiers de quelques Ko : il n'y a rien à optimiser.
> 3. Ce choix se fait **à la création et ne se change plus** après.
>
> Équivalent Azure : **ADLS Gen2** (*hierarchical namespace* d'un Storage Account). AWS : **S3 Express One Zone**
> (*directory buckets*).
>
> Une option **Anywhere Cache** (cache SSD par zone, pour les lectures intensives) peut aussi apparaître dans cette
> section : elle est payante, et inutile ici.

#### ⌨️ gcloud

La création ne propose pas d'option de versioning : il faut **deux commandes**.
```bash
# 1. créer le bucket
gcloud storage buckets create gs://opspilot-dev-518111-tfstate \
  --location=europe-west1 \
  --default-storage-class=STANDARD \
  --uniform-bucket-level-access \
  --public-access-prevention

# 2. activer le versioning
gcloud storage buckets update gs://opspilot-dev-518111-tfstate --versioning
```
Sous PowerShell, il faut utiliser `gcloud.cmd` et remplacer les `\` de fin de ligne par des **backticks** `` ` ``,
ou tout écrire sur une seule ligne.

#### ✅ Vérification
```bash
gcloud storage buckets describe gs://opspilot-dev-518111-tfstate \
  --format="yaml(name,location,default_storage_class,uniform_bucket_level_access,public_access_prevention,versioning_enabled,soft_delete_policy,lifecycle_config)"
```
Résultat attendu : `location: EUROPE-WEST1`, `default_storage_class: STANDARD`,
`uniform_bucket_level_access: true`, `public_access_prevention: enforced`, `versioning_enabled: true`,
`retentionDurationSeconds: '604800'` (7 jours), et une seule règle de cycle de vie, `numNewerVersions: 10`
(voir ci-dessous).

Dans la console : **Cloud Storage → Buckets → le bucket → onglet Configuration**.

#### 🔄 Le cycle de vie (*lifecycle*) des versions

Le **cycle de vie** est un ensemble de **règles automatiques** que GCS applique aux objets, environ une fois par
jour (de façon asynchrone) : supprimer, ou changer de classe de stockage, selon des conditions.

**⚠️ Piège rencontré** : quand on coche *Gestion des versions des objets*, la console propose « nombre maximal
de versions » et « expiration des versions non actuelles ». Elle les convertit en règles de cycle de vie.
Avec les valeurs proposées, on a obtenu :

```yaml
rule:
- action: {type: Delete}
  condition: {isLive: false, numNewerVersions: 1}      # toute version non actuelle a ≥ 1 version plus récente → tout est supprimé
- action: {type: Delete}
  condition: {daysSinceNoncurrentTime: 1}              # et de toute façon, après 1 jour
```

Résultat : **toutes les anciennes versions du state disparaissent**. Il ne reste que les 7 jours de soft delete.
Le versioning est activé, mais il ne sert presque à rien.

**Règle retenue pour le state** : garder les **10 dernières versions précédentes**, sans limite de durée.
`numNewerVersions: 10` supprime une version dès que 10 versions plus récentes existent.

- **Console** : bucket → onglet **Cycle de vie** → supprimer les règles existantes → **Ajouter une règle** →
  action **Supprimer l'objet** → condition **Nombre de versions plus récentes = 10** → **Créer**.
- **gcloud** : écrire la règle dans un fichier JSON, puis l'appliquer.
  ```json
  {"rule": [{"action": {"type": "Delete"}, "condition": {"isLive": false, "numNewerVersions": 10}}]}
  ```
  ```bash
  gcloud storage buckets update gs://opspilot-dev-518111-tfstate --lifecycle-file=lifecycle.json
  ```

**Leçon** : la console ajoute parfois des réglages « utiles » par défaut. Il faut **toujours vérifier la
configuration réelle** avec `describe` après une création à la main.

#### ⚠️ Pièges
- **Nom déjà pris** (`409 ... already exists`) : quelqu'un dans le monde utilise déjà ce nom. Il faut en choisir un autre.
- **Ne jamais modifier le state à la main** ni le supprimer. Si besoin, on passe par `terraform state ...`.
- **Supprimer le bucket = perdre la mémoire de Terraform.** L'infra continue d'exister, mais Terraform ne la
  connaît plus.
- Le versioning garde **toutes** les versions. Pour un state de quelques Ko, c'est négligeable. Sur de gros
  volumes, il faudrait une **règle de cycle de vie** pour purger les vieilles versions.
- Le projet a une **IAM au niveau projet** : en tant que propriétaire, tu as accès au bucket. Plus tard, le
  *deployer* recevra un rôle **sur ce bucket uniquement** (moindre privilège).

#### 💰 Coût
- Stockage Standard à `europe-west1` : environ **0,02 $ par Go et par mois**. Un state de quelques Ko coûte
  donc une fraction de centime.
- ⚠️ Le niveau gratuit permanent de Cloud Storage (5 Go) ne concerne que **certaines régions américaines**
  (`us-east1`, `us-west1`, `us-central1`). En Europe, c'est payant, mais négligeable ici.
- Les opérations (lectures et écritures) sont facturées par milliers : quelques centimes au plus sur tout le projet.

**🎯 À retenir pour un entretien** : « Le state Terraform est la mémoire de l'infra. Je le stocke dans un
bucket GCS privé, versionné, avec accès uniforme IAM et blocage de l'accès public. Le backend gcs fournit le
verrouillage, ce qui évite deux apply concurrents. C'est la seule ressource créée à la main, parce que
Terraform en a besoin pour démarrer. »

**Équivalences** : sur Azure, un **Storage Account** avec un **Blob container** et le backend `azurerm` (verrou par
*lease* du blob). Sur AWS, un **bucket S3** avec le backend `s3` (verrou natif `use_lockfile`, autrefois une
table DynamoDB).

---

### 3b. Premier code Terraform : brancher Terraform sur le bucket

**Objectif** : écrire la configuration minimale de `infra/terraform/envs/dev/`, puis lancer `terraform init`
(Terraform télécharge le provider et se connecte au bucket) et `terraform plan` (résultat attendu : « No changes »).
**Aucune ressource n'est créée** à cette étape. On pose seulement les fondations.

#### Comment Terraform parle à GCP

```
  Tes fichiers .tf  ──►  Terraform (le moteur)  ──►  Provider google (un plugin)  ──►  API GCP
  « ce que je veux »     compare code / state /      traduit chaque ressource          (Storage, IAM,
                         réalité, calcule le plan    en appels d'API REST              Artifact Registry…)
                                    │
                                    └──► state dans gs://opspilot-dev-518111-tfstate (backend gcs)
```

- **Terraform** lui-même ne connaît aucun cloud. C'est un moteur générique qui compare et planifie.
- Le **provider** est un **plugin**, téléchargé depuis le *Terraform Registry*. Il sait parler à une plateforme :
  `hashicorp/google` pour GCP, `azurerm` pour Azure, `aws` pour AWS, mais aussi GitHub, Datadog… Il utilise les **ADC**
  (étape 2h) pour s'authentifier.
- Le **backend** dit **où** stocker le state.

#### Le langage : HCL en 30 secondes

Terraform s'écrit en **HCL** (*HashiCorp Configuration Language*), un langage **déclaratif** : on décrit le
**résultat voulu**, pas les étapes pour y arriver.

```hcl
# un commentaire
<TYPE_DE_BLOC> "<LABEL_1>" "<LABEL_2>" {
  argument = valeur                 # chaîne "texte", nombre 3, booléen true, liste [..], map { cle = valeur }
  autre    = var.region             # référence à une variable
}
```
Exemple : `resource "google_storage_bucket" "images" { name = "..." }` correspond au type de bloc `resource`, au
type de ressource `google_storage_bucket` et au nom local `images`. On y fait référence avec
`google_storage_bucket.images`.

#### Les fichiers, un rôle chacun

Terraform lit **tous les `.tf` d'un dossier** comme un seul ensemble, sans ordre particulier. Le découpage en fichiers
est une **convention** pour s'y retrouver.

| Fichier | Rôle | Commité ? |
|---|---|---|
| `versions.tf` | versions exigées de Terraform et des providers | ✅ |
| `backend.tf` | où stocker le state (bucket GCS) | ✅ |
| `providers.tf` | configuration du provider google (projet, région, labels) | ✅ |
| `variables.tf` | **déclaration** des variables (nom, type, description) | ✅ |
| `terraform.tfvars` | **valeurs** des variables pour cet environnement | ✅ ici (rien de secret) |
| `main.tf` | les ressources (à partir de 3c) | ✅ |
| `outputs.tf` | valeurs affichées après `apply` (à partir de 3c) | ✅ |
| `.terraform.lock.hcl` | versions **exactes** et empreintes des providers téléchargés (créé par `init`) | ✅ **obligatoire** |
| `.terraform/` | cache local : binaire du provider, config du backend (créé par `init`) | ❌ jamais |
| `*.tfstate` | state local | ❌ jamais (il est dans le bucket) |

#### Les noms de fichiers sont-ils imposés ?

**Pour les `.tf` : non, seule l'extension compte.** Terraform charge tous les fichiers `*.tf` (et `*.tf.json`) du
dossier courant, **sans tenir compte de leur nom ni de leur ordre**, et les fusionne. On pourrait tout mettre
dans un seul `toto.tf`, et le résultat serait identique. Deux limites :
- les **sous-dossiers ne sont pas lus** : un sous-dossier est un autre « module » ;
- un même élément ne peut pas être déclaré deux fois, même dans deux fichiers différents (sinon : erreur `Duplicate`).

**Mais quelques noms ont un sens spécial :**

| Nom | Effet |
|---|---|
| `terraform.tfvars` / `terraform.tfvars.json` | chargé **automatiquement** |
| `*.auto.tfvars` | chargés **automatiquement** (par ordre alphabétique) |
| tout autre `.tfvars` (par ex. `prod.tfvars`) | **ignoré**, sauf avec `-var-file=prod.tfvars` |
| `override.tf`, `*_override.tf` | fusionnés **par-dessus** les autres fichiers pour remplacer des valeurs : à éviter, car ça rend le code difficile à lire |
| `.terraform.lock.hcl` | nom fixe, créé et géré par `terraform init` |
| `*.tftest.hcl` | fichiers de tests (`terraform test`) |

**Les noms qu'on utilise sont une convention** (recommandée par le *style guide* de HashiCorp). Elle est
précieuse en équipe : n'importe quel ingénieur Terraform sait où chercher les variables, le backend…
- `main.tf`, `variables.tf`, `outputs.tf` : le trio de base de tout module ;
- `versions.tf` (parfois `terraform.tf`), `providers.tf`, `backend.tf`, `locals.tf` ;
- quand `main.tf` grossit, on découpe **par domaine** : `artifact_registry.tf`, `iam.tf`, `wif.tf`, `network.tf`.

#### Fichier 1 : `versions.tf`

```hcl
terraform {
  required_version = "~> 1.17"          # Terraform >= 1.17 et < 2.0

  required_providers {
    google = {
      source  = "hashicorp/google"      # registry.terraform.io/hashicorp/google
      version = "~> 8.12"               # >= 8.12 et < 9.0
    }
  }
}
```
**Pourquoi fixer les versions ?** Une nouvelle **version majeure** (9.0) peut changer le comportement ou
supprimer des arguments. Sans contrainte, un `init` sur une autre machine pourrait prendre une autre version, et
le même code donnerait un résultat différent.

**L'opérateur `~>`** (dit *pessimistic constraint*) autorise uniquement le **dernier chiffre indiqué** à augmenter :
- `~> 8.12` accepte 8.12, 8.13, 8.40, mais pas 9.0 ;
- `~> 8.12.0` accepte 8.12.1, 8.12.5, mais pas 8.13.

#### Fichier 2 : `backend.tf`

```hcl
terraform {
  backend "gcs" {
    bucket = "opspilot-dev-518111-tfstate"
    prefix = "envs/dev"                 # state stocké dans gs://.../envs/dev/default.tfstate
  }
}
```
⚠️ **Le bloc backend n'accepte pas de variables** (`var.xxx` interdit). Il est lu **avant** tout le reste, au
moment de `init`, alors que les variables ne sont pas encore évaluées. On écrit donc les valeurs en dur. (Pour
plusieurs environnements, on peut aussi utiliser `terraform init -backend-config=...`.)

**Que veut dire `"gcs"` ?** Ce n'est **pas une variable**, c'est le **label** du bloc `backend` : il indique le
**type de backend**. `gcs` = **G**oogle **C**loud **S**torage, le même service que le préfixe `gs://` des chemins
de buckets. On lit donc `backend "gcs" { ... }` comme « stocke le state dans Cloud Storage, avec ces réglages ».

Les types de backend sont **intégrés à Terraform**, contrairement aux providers qu'on télécharge. Les principaux :

| Type | Stockage du state | Verrou |
|---|---|---|
| `local` (défaut, si aucun bloc backend) | fichier `terraform.tfstate` dans le dossier courant | fichier local |
| **`gcs`** | bucket Google Cloud Storage | objet `.tflock` dans le bucket |
| `s3` | bucket AWS S3 | `use_lockfile` (ou DynamoDB, ancien) |
| `azurerm` | Blob container d'un Storage Account Azure | *lease* du blob |
| `cloud` / `remote` | HCP Terraform (offre SaaS de HashiCorp) | géré par le service |
| `pg`, `kubernetes`, `consul`, `http` | PostgreSQL, Secret Kubernetes, Consul, API HTTP | variable selon le type |

Chaque type a **ses propres arguments**. Pour `gcs` : `bucket` (obligatoire), `prefix`, et en options avancées
`impersonate_service_account` (agir en tant qu'un SA) ou `kms_encryption_key` (chiffrer le state avec sa propre clé).
⚠️ L'argument `credentials` (chemin vers une clé JSON) existe, mais **on ne l'utilise pas** : on reste sur les ADC.

Le **`prefix`** est le « dossier » du state dans le bucket. Il permet à plusieurs configurations de partager un
bucket sans se marcher dessus.

#### Fichier 3 : `variables.tf`

```hcl
variable "project_id" {
  description = "GCP project ID hosting the dev environment."
  type        = string
}

variable "region" {
  description = "Default GCP region for regional resources."
  type        = string
  default     = "europe-west1"
}

variable "environment" {
  description = "Environment name, used in labels and resource names."
  type        = string
  default     = "dev"
}
```
Une variable **sans `default`** est **obligatoire** : Terraform la demande, ou la lit dans `terraform.tfvars`.
Le `type` sert de **validation** : une erreur de saisie est détectée avant tout appel à GCP.

#### Fichier 4 : `terraform.tfvars`

```hcl
project_id = "opspilot-dev-518111"
```
**Pourquoi séparer `variables.tf` et `terraform.tfvars` ?** C'est la même idée qu'en programmation, entre la
**signature d'une fonction** et **l'appel** de cette fonction :

```python
def deploy(project_id: str, region: str = "europe-west1"): ...   # variables.tf : QUELS paramètres existent
deploy(project_id="opspilot-dev-518111")                         # terraform.tfvars : AVEC QUELLES valeurs
```

| | `variables.tf` | `terraform.tfvars` |
|---|---|---|
| Contient | la **déclaration** : nom, type, description, défaut éventuel | les **valeurs** pour un environnement donné |
| Change quand… | on ajoute un paramètre au code | on change d'environnement ou de projet |
| Analogie | le **formulaire** vierge | le formulaire **rempli** |

Ce que la séparation apporte :
1. **Réutilisation** : le même code sert pour `dev` et pour `prod`, seules les valeurs changent. Plus tard, les
   ressources iront dans `infra/terraform/modules/`, et `envs/dev` et `envs/prod` appelleront ces modules avec
   leurs propres `.tfvars`.
2. **Sécurité contre l'erreur de cible** : pas de `default` pour `project_id`. Si la valeur manque, Terraform la
   **demande** au lieu d'agir en silence sur un projet par défaut, qui pourrait être le mauvais.
3. **Gestion des secrets** : les valeurs sensibles ne vont ni dans le code ni dans un `.tfvars` commité. Elles
   passent par une variable d'environnement `TF_VAR_<nom>` ou par un `*.auto.tfvars` ignoré par Git (déjà dans
   le `.gitignore`).
4. **Lisibilité** : un coup d'œil au `.tfvars` montre comment un environnement est configuré.

**D'où viennent les valeurs ? (ordre de priorité, la dernière source gagne)**
1. `default` dans `variables.tf` (utilisé seulement si aucune autre source ne donne de valeur) ;
2. variables d'environnement `TF_VAR_project_id` ;
3. `terraform.tfvars` (chargé automatiquement) ;
4. `*.auto.tfvars` (chargés automatiquement, par ordre alphabétique) ;
5. `-var-file=prod.tfvars` et `-var="project_id=..."` sur la ligne de commande.

Si une variable obligatoire n'a de valeur nulle part, `plan` la **demande** de façon interactive.

Terraform charge **automatiquement** `terraform.tfvars`. Ici rien n'est secret : un ID de projet n'est pas une
information sensible. Un **secret** ne va **jamais** dans un `.tfvars` commité. Il passe par Secret Manager ou par
une variable d'environnement `TF_VAR_<nom>`.

#### Fichier 5 : `providers.tf`

```hcl
provider "google" {
  project = var.project_id              # projet par défaut de chaque ressource
  region  = var.region                  # région par défaut des ressources régionales

  default_labels = {                    # labels ajoutés automatiquement à toutes les ressources qui les supportent
    project     = "opspilot"
    environment = var.environment
    managed_by  = "terraform"
  }
}
```
**Les labels**, ce sont des étiquettes `clé = valeur` posées sur les ressources (l'équivalent des **tags**
Azure et AWS). Ils servent à :
- **filtrer la facture** par projet ou par environnement (rapport de facturation → regrouper par label) ;
- savoir **qui gère** une ressource : `managed_by = terraform` veut dire « ne pas modifier à la main » ;
- faire des recherches et de l'automatisation.

Contraintes : minuscules, chiffres, `_` et `-` uniquement, 63 caractères maximum.

**Vocabulaire de la console en français** : *label* = **Libellé**. Dans un formulaire : section **Libellés** →
**Ajouter un libellé** → champs **Clé** et **Valeur**.

⚠️ **Libellé ≠ tag sur GCP** (alors que sur Azure et AWS, « tag » désigne la même chose qu'un label) :

| | **Libellé** (*label*) | **Tag** (*Resource Manager tag*) |
|---|---|---|
| Sert à | **organiser** : facturation, filtres, recherche | **gouverner** : conditions IAM, Organization Policies, règles de pare-feu |
| Défini | librement, sur chaque ressource (`clé = valeur`) | d'abord au niveau de l'**organisation** ou du projet (clés et valeurs autorisées), puis attaché aux ressources |
| Droits | ceux de la ressource | rôles dédiés (`tagAdmin`, `tagUser`) |
| Dans OpsPilot | ✅ utilisés partout (`default_labels`) | ❌ inutiles (pas d'organisation) |

Pour la **facture**, ce sont les **libellés** qui comptent.

On ne met **aucun identifiant** dans le provider : il utilise les **ADC** tout seul.

#### `terraform init` : ce qui se passe

```bash
cd infra/terraform/envs/dev
terraform init
```

**📍 Depuis quel dossier ?** Toujours **le dossier qui contient les `.tf`**, ici `infra/terraform/envs/dev`, et
**pas la racine du repo**. Terraform ne travaille que sur le **dossier courant**, appelé le **module racine**
(*root module*), et ne lit pas les sous-dossiers. Lancé à la racine du repo, où il n'y a aucun `.tf`, il répond
`Terraform initialized in an empty directory!` et ne fait rien d'utile.

Chaque dossier d'environnement est **indépendant** : `envs/dev` et plus tard `envs/prod` auront chacun leur
`init`, leur `.terraform/`, leur lock file et leur state.

Alternative sans changer de dossier : l'option `-chdir`, utile dans les scripts et en CI.
```bash
terraform -chdir=infra/terraform/envs/dev init      # depuis la racine du repo
```
1. **Lecture du backend** : connexion au bucket avec les ADC. Si l'accès échoue (bucket absent, droits
   insuffisants, ADC manquantes), l'init s'arrête ici.
2. **Téléchargement du provider** `hashicorp/google` 8.x dans `.terraform/providers/`, soit plusieurs dizaines de Mo.
3. **Création de `.terraform.lock.hcl`**, qui fixe la version exacte choisie (par ex. 8.12.0) et ses **empreintes**
   (*hashes*). Les prochains `init` reprendront **exactement** cette version, et vérifieront que le binaire n'a pas
   été altéré.

Résultat attendu : `Terraform has been successfully initialized!`

**Ce qu'on observe après `init`** (constaté sur OpsPilot)
- **Dans le bucket**, l'objet `envs/dev/default.tfstate` est **déjà créé** : le backend gcs initialise un state
  vide pour le *workspace* `default`. Le nom vient du `prefix` (`envs/dev`) + `<workspace>.tfstate`.
- **`.terraform/terraform.tfstate`** (en local) : ce n'est **pas** le state de l'infra. Il contient seulement la
  **config du backend** (type `gcs`, bucket, prefix), mémorisée par `init`. C'est une raison de plus de ne jamais
  committer `.terraform/`.
- **`.terraform/providers/registry.terraform.io/hashicorp/google/8.12.0/windows_amd64/`** : le binaire du provider.
- **`.terraform.lock.hcl`** contient `version = "8.12.0"`, `constraints = "~> 8.12"` et deux types d'empreintes :
  - **`h1:`** : empreinte du provider **décompressé**, calculée localement, donc **uniquement pour Windows** ici ;
  - **`zh:`** : empreintes des **archives zip** publiées par le Registry, **une par plateforme** (Linux, macOS,
    Windows…).

  Les `zh:` suffisent en général pour qu'un `init` sous Linux vérifie le téléchargement. Ajouter les `h1:` de
  Linux avec `terraform providers lock` reste la pratique recommandée : la vérification est complète et le lock
  file ne change plus quand la CI tourne.

#### `terraform plan` : la première vérification

```bash
terraform plan
```
Résultat attendu : `No changes. Your infrastructure matches the configuration.` C'est normal, il n'y a encore
aucune ressource. Ce `plan` prouve que **toute la chaîne fonctionne** : code valide, provider chargé, ADC
acceptées, state lisible dans le bucket.

#### Autres commandes utiles

```bash
terraform fmt              # reformate le code au style standard (indentation, alignement des =)
terraform fmt -check       # vérifie sans modifier : utilisé par la CI
terraform validate         # vérifie la syntaxe et la cohérence, sans appeler GCP
terraform providers        # liste les providers requis
```

#### ✅ Vérification
- `terraform init` affiche « successfully initialized ».
- `terraform plan` affiche « No changes ».
- `.terraform.lock.hcl` existe, et `.terraform/` n'apparaît **pas** dans `git status` (grâce au `.gitignore`).
- Côté bucket : `gcloud storage ls -r gs://opspilot-dev-518111-tfstate` montre `envs/dev/default.tfstate`,
  créé dès l'`init`.

#### ⚠️ Pièges
- **Lock file multi-plateforme** : sous Windows, `init` ne calcule l'empreinte `h1:` que pour `windows_amd64`. La
  CI tourne sous **Linux** : selon les cas, elle échoue à la vérification ou modifie le lock file. Solution :
  `terraform providers lock -platform=windows_amd64 -platform=linux_amd64`, puis commit du lock file.
- **Modifier `backend.tf`** (bucket ou prefix) exige de relancer `terraform init`, avec `-migrate-state` pour
  déplacer le state existant, ou `-reconfigure` pour repartir de zéro.
- **`Error: storage: bucket doesn't exist`** ou **`403`** : faute de frappe dans le nom du bucket, ou ADC absentes
  ou expirées. Il faut relancer `gcloud auth application-default login`.
- **Ne jamais committer `.terraform/`** : il contient des binaires lourds et la config locale du backend.

💰 **Coût** : nul. `init` et `plan` ne créent rien. Ils font seulement quelques lectures d'API et du bucket.

**🎯 À retenir pour un entretien** : « Une configuration Terraform, c'est un moteur générique, des providers
(plugins) dont je fixe les versions avec `~>` et un lock file commité, et un backend distant pour le state.
`init` prépare le dossier, `plan` montre l'écart entre le code et la réalité, `apply` l'applique. Pas
d'identifiants dans le code : le provider utilise les ADC en local et la WIF en CI. »

**Équivalences** : c'est le même Terraform partout, seul le provider change (`azurerm`, `aws`). Les outils natifs
équivalents sont **Bicep / ARM** sur Azure, **CloudFormation / CDK** sur AWS, et **Infrastructure Manager**
(Terraform managé) sur GCP.

---

### 3c. Artifact Registry : l'entrepôt des images et des paquets

**Démarche choisie** (principe *ClickOps → IaC* de la [section 0](#0-méthode-de-travail)) :
1. **créer les dépôts dans la console**, pour voir chaque option et savoir le refaire sans Terraform ;
2. **inspecter** avec gcloud ;
3. **supprimer** ces dépôts ;
4. **les recréer avec Terraform** (étape 3c-bis), avec exactement les mêmes options.

> 💡 Alternative en entreprise : au lieu de supprimer puis recréer, on peut **importer** une ressource existante
> dans Terraform (bloc `import { ... }`, puis `plan` et `apply`). C'est utile quand la ressource contient déjà des
> données ou est en production. Ici les dépôts sont vides : supprimer et recréer est plus simple et plus formateur.

#### Qu'est-ce qu'Artifact Registry ?

Un **registre d'artefacts** : un entrepôt privé où l'on stocke ce que la CI **fabrique**, pour que les
environnements d'exécution le **récupèrent**.

```
  GitHub Actions (CI)                         Artifact Registry                        Cloud Run
  docker build  ──── docker push ────►  europe-west1-docker.pkg.dev/            ◄──── tire l'image
                                        opspilot-dev-518111/opspilot-docker/          au déploiement
                                        ingestion:3f2a9c1   (tag = SHA du commit)
```

- **Artefact** = un produit de build : **image Docker**, paquet **Python** (wheel), npm, Maven, Go…
- **Dépôt** (*repository*) = un conteneur d'artefacts d'**un seul format**, dans **une région**.
- Successeur de **Container Registry** (`gcr.io`), arrêté : on utilise uniquement Artifact Registry.

**Dans OpsPilot**
| Dépôt | Format | Contenu |
|---|---|---|
| `opspilot-docker` | Docker | images des services `ingestion`, `ml`, `agent`, déployées sur Cloud Run |
| `opspilot-python` | Python | paquet interne `opspilot-common`, partagé entre les services |

**Image Docker ou paquet Python : qui contient quoi ?**

| | Dépôt Docker | Dépôt Python |
|---|---|---|
| Contient | des **images** : un service **complet et prêt à tourner** (Linux minimal + Python + dépendances + code) | des **paquets** (*wheels* `.whl`) : une **bibliothèque** à installer avec `pip` ou `uv` |
| Consommé par | **Cloud Run**, qui **exécute** l'image | un **build** (un Dockerfile, un poste de dev), qui **installe** le paquet |
| Analogie | un plat cuisiné, prêt à servir | un ingrédient, utilisé pour cuisiner |
| Exemple OpsPilot | `opspilot-docker/ingestion:3f2a9c1` | `opspilot-common==0.1.0` |

Ce ne sont **pas des scripts** qu'on stocke dans le dépôt Python, mais des **bibliothèques versionnées**,
installables comme n'importe quel paquet PyPI (`pip install opspilot-common --index-url ...`).

```
libs/common ──(CI: uv build)──► opspilot-common-0.1.0.whl ──push──► dépôt Python
                                                                         │ pip install
services/ingestion ──(CI: docker build)── Dockerfile ◄──────────────────┘
                     └──push──► dépôt Docker ──► Cloud Run exécute l'image
```

**Honnêtement : le dépôt Python est-il indispensable ici ?** Non. Dans notre **monorepo**, les services peuvent
inclure `libs/common` **directement depuis les sources** (workspace uv), sans passer par un dépôt. Un dépôt de
paquets devient indispensable quand :
- **d'autres repos ou équipes** doivent installer la bibliothèque ;
- on veut publier des **versions figées** (0.1.0, 0.2.0) et les faire évoluer indépendamment des services ;
- on veut un **cache ou proxy de PyPI** (mode *Distant*) pour contrôler les dépendances externes. C'est un sujet de
  sécurité de la *supply chain*.

Dans OpsPilot, il sert surtout à **démontrer la publication d'un paquet interne par la CI**, ce qui est une
compétence courante en entreprise. Son coût est nul tant qu'il reste petit.

**Anatomie d'une adresse d'image**
```
europe-west1-docker.pkg.dev / opspilot-dev-518111 / opspilot-docker / ingestion : 3f2a9c1
└── région + format ──────┘   └── projet ───────┘   └── dépôt ────┘   └ image ┘   └ tag ┘
```

#### Les options d'un dépôt, une par une

| Option | Choix | Pourquoi |
|---|---|---|
| **Nom** | `opspilot-docker` / `opspilot-python` | minuscules, chiffres, tirets. Unique **dans le projet et la région** (pas au monde, contrairement aux buckets) |
| **Format** | Docker / Python | un dépôt = un format, définitif |
| **Mode** | **Standard** | *Standard* : on y pousse ses propres artefacts. *Distant* (*remote*) : **cache** d'un registre public (Docker Hub, PyPI). *Virtuel* : **façade unique** devant plusieurs dépôts. |
| **Type d'emplacement** | **Région** `europe-west1` | même région que Cloud Run, donc tirage rapide et **sans frais de transfert**. Définitif. |
| **Description** | une phrase | lisibilité |
| **Libellés** | `project=opspilot`, `environment=dev`, `managed_by=console` | filtrer la facture. `managed_by=console` signale que la ressource est créée à la main (Terraform mettra `terraform`) |
| **Tags immuables** (Docker) | **activé** | un tag ne peut plus être **réassigné** à une autre image. `ingestion:3f2a9c1` désignera toujours la même image : traçabilité et sécurité (personne ne remplace une image en douce). Conséquence : on tague par **SHA de commit**, jamais `latest`. |
| **Chiffrement** | clé gérée par Google | comme pour le bucket ; CMEK inutile ici |
| **Analyse des failles** (Docker) | **désactivée** | elle exige l'API *Container Scanning* et coûte environ **0,26 $ par image analysée**. On scannera plutôt les images **gratuitement dans la CI** (par ex. avec Trivy). |
| **Règles de nettoyage** (Docker) | voir ci-dessous | éviter l'accumulation d'images, donc de coûts |

**Les règles de nettoyage (*cleanup policies*)**

Chaque push ajoute une image. Sans nettoyage, le stockage (et la facture) grossit indéfiniment. Les règles :
- une règle **Supprimer** (*Delete*) désigne ce qu'on **peut** effacer, selon l'âge et l'état du tag ;
- une règle **Conserver** (*Keep*) **protège** des artefacts. Elle **l'emporte** sur les règles de suppression.

Pour `opspilot-docker` :
| Nom | Type | Condition | Effet |
|---|---|---|---|
| `delete-older-than-30d` | Supprimer | tout état de tag, plus ancien que **30 jours** | les vieilles images partent… |
| `keep-10-most-recent` | Conserver | les **10 versions** les plus récentes | … sauf les 10 dernières, gardées quel que soit leur âge (pour un retour arrière) |

**Simulation (*dry run*) ou suppression réelle ?** En mode **simulation**, GCP **journalise** ce qu'il aurait
supprimé, sans rien effacer. C'est le bon réflexe sur un dépôt qui contient déjà des images en production. Notre
dépôt étant vide, on choisit directement **Supprimer les artefacts**.

Pour `opspilot-python` : **aucune règle de nettoyage**. Les versions d'un paquet doivent rester disponibles, car
d'anciens services peuvent en dépendre. Les tags immuables ne s'appliquent pas : un dépôt Python refuse de toute
façon de republier une même version.

#### 🖥️ Console : créer les deux dépôts

☰ → **Artifact Registry** → **Dépôts** → **Créer un dépôt**

**Dépôt 1 : `opspilot-docker`**
1. **Nom** : `opspilot-docker`
2. **Format** : **Docker**
3. **Mode** : **Standard**
4. **Type d'emplacement** : **Région**, puis `europe-west1 (Belgique)`
5. **Description** : `Docker images of the OpsPilot services (dev).`
6. **Libellés** : `project` = `opspilot`, `environment` = `dev`, `managed_by` = `console`
7. **Tags immuables** : **Activé**
8. **Chiffrement** : **Clé gérée par Google**
9. **Analyse des failles** : **Désactivé**
10. **Règles de nettoyage** : choisir **Supprimer les artefacts**, puis **Ajouter une règle** deux fois :
    - `delete-older-than-30d` : type **Suppression conditionnelle**, état du tag **Tout état de tag**, plus ancien que **30d** ;
    - `keep-10-most-recent` : type **Conserver les versions les plus récentes**, nombre à conserver **10**.
11. **Créer**

**Dépôt 2 : `opspilot-python`**
1. **Nom** : `opspilot-python`, **Format** : **Python**, **Mode** : **Standard**
2. **Région** `europe-west1`, **Description** : `Internal Python packages of OpsPilot (dev).`
3. Mêmes **libellés**, clé gérée par Google, **aucune** règle de nettoyage
4. **Créer**

#### ⌨️ gcloud (équivalent, pour référence)

```bash
gcloud artifacts repositories create opspilot-docker \
  --repository-format=docker --location=europe-west1 \
  --description="Docker images of the OpsPilot services (dev)." \
  --labels=project=opspilot,environment=dev,managed_by=gcloud \
  --immutable-tags --disable-vulnerability-scanning

gcloud artifacts repositories set-cleanup-policies opspilot-docker \
  --location=europe-west1 --policy=cleanup-policy.json     # sans --dry-run = suppression réelle

gcloud artifacts repositories create opspilot-python \
  --repository-format=python --location=europe-west1 \
  --description="Internal Python packages of OpsPilot (dev)." \
  --labels=project=opspilot,environment=dev,managed_by=gcloud
```
Contenu de `cleanup-policy.json` :
```json
[
  {"name": "delete-older-than-30d", "action": {"type": "Delete"},
   "condition": {"tagState": "any", "olderThan": "30d"}},
  {"name": "keep-10-most-recent", "action": {"type": "Keep"},
   "mostRecentVersions": {"keepCount": 10}}
]
```

#### ✅ Vérification
```bash
gcloud artifacts repositories list --location=europe-west1
gcloud artifacts repositories describe opspilot-docker --location=europe-west1
```
Points à contrôler : `format: DOCKER`, `mode: STANDARD_REPOSITORY`, `dockerConfig.immutableTags: true`,
les `labels`, les deux `cleanupPolicies`, et `cleanupPolicyDryRun` absent ou `false`.

**Le service agent apparaît** : la création du premier dépôt fait naître le compte géré par Google
`service-<NUMÉRO_DU_PROJET>@gcp-sa-artifactregistry.iam.gserviceaccount.com`, avec le rôle
`roles/artifactregistry.serviceAgent`. Visible dans **IAM** en cochant « Inclure les attributions de rôles
fournies par Google ».

**🔎 Ce que la vérification a montré** (création console du 2026-12-23)

| Point | Attendu | Obtenu | Leçon |
|---|---|---|---|
| Format, mode, région | DOCKER / PYTHON, `STANDARD_REPOSITORY`, `europe-west1` | ✅ conforme | |
| Tags immuables | `immutableTags: true` | ✅ | |
| Analyse des failles | désactivée | ✅ `SCANNING_DISABLED` (« API containerscanning.googleapis.com is not enabled ») | sans l'API, aucun scan ni aucun coût |
| Libellés | 3 libellés | ✅ | |
| Nom de la règle Keep | `keep-10-most-recent` | ⚠️ `' keep-10-most-recent'` (**espace** au début) | une faute de saisie invisible dans la console, visible dans `describe` |
| État du tag (règle Delete) | tout état de tag (`ANY`) | ⚠️ `TAGGED` | seules les images **taguées** seraient nettoyées ; les images **sans tag** (push échoués, couches orphelines) s'accumuleraient |
| `olderThan` | 30 jours | ✅ `2592000s` | l'API exprime les durées **en secondes** (30 × 86 400) |
| Dépôt Python | aucune règle | ✅, mais `cleanupPolicyDryRun: true` | la console active la **simulation** par défaut ; sans règle, aucun effet |
| Service agent | créé au premier dépôt | ✅ `service-<NUMÉRO>@gcp-sa-artifactregistry.iam.gserviceaccount.com`, rôle `roles/artifactregistry.serviceAgent` | |

**🎯 Leçon ClickOps vs IaC** : dans la console, une espace parasite ou un mauvais choix dans une liste déroulante
passe inaperçu, et rien ne le trace. Avec Terraform, la valeur est **écrite, relue en revue de code et
versionnée**. C'est exactement pour ça qu'on code l'infrastructure.

#### 🗑️ Supprimer les dépôts (avant de les recréer avec Terraform)

- **Console** : Artifact Registry → Dépôts → cocher le dépôt → **Supprimer** → confirmer.
- **gcloud** : `gcloud artifacts repositories delete opspilot-docker --location=europe-west1`

⚠️ Supprimer un dépôt supprime **tous ses artefacts**, sans soft delete. Ici les dépôts sont vides.

#### ⚠️ Pièges
- **Région et format sont définitifs** : une erreur oblige à supprimer et recréer le dépôt.
- **Tags immuables et `latest`** : un deuxième `docker push ...:latest` est **refusé**. C'est voulu : on tague par SHA.
- **Analyse des failles** : l'activer active l'API *Container Scanning*, qui facture **chaque image poussée**.
- **Règles de nettoyage** : elles s'exécutent en **arrière-plan** (environ une fois par jour), pas immédiatement.
- **Authentification Docker** : pour pousser depuis le PC, il faudra `gcloud auth configure-docker europe-west1-docker.pkg.dev`.
  On le verra au Sprint 1.

#### 💰 Coût
- **0,5 Go gratuits** par mois (par compte de facturation), puis environ **0,10 $ par Go et par mois**.
- Transfert **gratuit** vers Cloud Run dans la **même région**.
- Un dépôt vide ne coûte rien.

**🎯 À retenir pour un entretien** : « Artifact Registry stocke les images de la CI. Un dépôt par format, dans la
même région que Cloud Run. Tags immuables et tags par SHA de commit pour la traçabilité, des règles de nettoyage
pour maîtriser les coûts, et le scan de vulnérabilités dans la CI. »

**Équivalences** : sur Azure, **Azure Container Registry** (ACR) pour Docker et **Azure Artifacts** pour Python.
Sur AWS, **ECR** pour Docker et **CodeArtifact** pour Python.

---

### 3c-bis. Recréer les dépôts avec Terraform

**Objectif** : écrire les deux dépôts en code, lire le `plan`, puis lancer le premier `apply` du projet.

#### Anatomie d'un bloc `resource`

```hcl
resource "google_artifact_registry_repository" "docker" {
#        └── type de ressource (provider_service_objet) ┘  └── nom LOCAL, dans le code uniquement
  repository_id = "opspilot-docker"     # argument simple : le nom RÉEL dans GCP
  docker_config {                       # bloc imbriqué : un groupe d'options
    immutable_tags = true
  }
}
```
- Le **type** dit quelle ressource créer : `google_` (provider) + `artifact_registry_repository` (objet).
- Le **nom local** (`docker`) sert seulement à **y faire référence** dans le code :
  `google_artifact_registry_repository.docker.registry_uri`. Il n'apparaît pas dans GCP.
- Les **arguments** : certains sont **obligatoires** (`repository_id`, `format`), d'autres **optionnels**, et
  certains sont **calculés** par GCP après la création (`registry_uri`, `create_time`). Ceux-là ne s'écrivent pas,
  ils se **lisent**.
- La **documentation** de chaque ressource se trouve sur le Registry : *registry.terraform.io → hashicorp/google →
  Resources → google_artifact_registry_repository*. On peut aussi lire le schéma localement avec
  `terraform providers schema -json`.

#### Fichier `artifact_registry.tf`

```hcl
# Docker images of the OpsPilot services, pulled by Cloud Run.
resource "google_artifact_registry_repository" "docker" {
  repository_id = "opspilot-docker"
  location      = var.region
  format        = "DOCKER"
  mode          = "STANDARD_REPOSITORY"
  description   = "Docker images of the OpsPilot services (${var.environment})."

  docker_config {
    immutable_tags = true
  }

  vulnerability_scanning_config {
    enablement_config = "DISABLED"
  }

  cleanup_policy_dry_run = false

  cleanup_policies {
    id     = "delete-older-than-30d"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "2592000s" # 30 days
    }
  }

  cleanup_policies {
    id     = "keep-10-most-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }
}

# Internal Python packages (opspilot-common), published by the CI.
resource "google_artifact_registry_repository" "python" {
  repository_id = "opspilot-python"
  location      = var.region
  format        = "PYTHON"
  mode          = "STANDARD_REPOSITORY"
  description   = "Internal Python packages of OpsPilot (${var.environment})."

  vulnerability_scanning_config {
    enablement_config = "DISABLED"
  }
}
```

**Les points qui méritent une explication**
- **`"${var.environment}"`** : c'est l'**interpolation**, qui insère la valeur d'une variable dans une chaîne. Le résultat
  ici est `"... (dev)."`.
- **Pas de `labels`** : le `default_labels` du provider ajoute automatiquement `project`, `environment` et
  `managed_by = "terraform"` à chaque ressource. Après l'apply, deux attributs calculés les montrent :
  `terraform_labels` (libellés venant de Terraform) et `effective_labels` (tous les libellés présents dans GCP).
- **`older_than = "2592000s"`** : on écrit la durée **comme l'API la renvoie** (en secondes). Avec `"30d"`, GCP
  répondrait `2592000s`, et Terraform pourrait voir une différence à chaque `plan` (un *diff perpétuel*).
- **`cleanup_policies` répété deux fois** : un bloc qui peut apparaître plusieurs fois, une fois par règle.
- **`vulnerability_scanning_config = DISABLED`** : sans ce bloc, la valeur serait `INHERITED`, et le scan
  démarrerait (de façon payante) le jour où quelqu'un activerait l'API Container Scanning. On écrit donc le choix
  **explicitement**.
- **Les écarts de la création console disparaissent** : le nom de la règle est écrit sans espace, l'état du tag
  est `ANY`, et `cleanup_policy_dry_run` est explicite. Tout est visible et relu.
- **`deletion_policy`** (non utilisé) : `"PREVENT"` ferait échouer tout `destroy` ou remplacement de la ressource.
  C'est un garde-fou à mettre **en prod**. En dev, on garde la valeur par défaut, `"DELETE"`.

#### Fichier `outputs.tf`

```hcl
output "docker_repository_uri" {
  description = "Base URI for pushing and pulling Docker images."
  value       = google_artifact_registry_repository.docker.registry_uri
}

output "python_repository_uri" {
  description = "Base URI of the internal Python package repository."
  value       = google_artifact_registry_repository.python.registry_uri
}
```
Un **output** affiche une valeur après l'`apply`, et la rend lisible par `terraform output`, par d'autres
configurations ou par la CI. Ici, c'est l'adresse des dépôts, que la CI utilisera pour `docker push`. Sa valeur
est `(known after apply)` dans le plan, car GCP la calcule à la création.

#### Lire un `terraform plan`

```
Terraform will perform the following actions:

  # google_artifact_registry_repository.docker will be created
  + resource "google_artifact_registry_repository" "docker" {
      + format        = "DOCKER"
      + registry_uri  = (known after apply)
      ...
    }

Plan: 2 to add, 0 to change, 0 to destroy.
```

| Symbole | Signification |
|---|---|
| `+` | **création** |
| `~` | **modification sur place** (la ressource reste la même) |
| `-` | **suppression** |
| `-/+` | **remplacement** : suppression **puis** recréation. ⚠️ Pour un dépôt, ça veut dire perdre ses images |
| `(known after apply)` | valeur calculée par GCP à la création |
| `# forces replacement` | l'argument modifié ne peut pas changer sur place (par ex. `location`, `format`) |

**Le réflexe** : lire **la dernière ligne** (`Plan: X to add, Y to change, Z to destroy`) et **chercher les
`destroy` et les `-/+`** avant tout `apply`.

**Ce que le premier plan d'OpsPilot a montré**
- **`goog-terraform-provisioned = "true"`** : un libellé que l'on n'a **pas écrit**. Le provider google (depuis la v6)
  l'ajoute automatiquement à toutes les ressources créées par Terraform. Il permet à Google, et à toi dans la console,
  de savoir qu'une ressource vient de Terraform. On peut le désactiver dans le provider avec
  `add_terraform_attribution_label = false`, mais il n'y a aucune raison de le faire.
- **`terraform_labels`** = les libellés gérés par Terraform (les tiens + `default_labels` + celui ci-dessus).
  **`effective_labels`** = tous les libellés qui seront présents dans GCP. Ici, les deux sont identiques.
- **`deletion_policy = "DELETE"`** : la valeur par défaut, affichée même si on ne l'a pas écrite.
- **`package_name_prefixes = []`, `tag_prefixes = []`…** : les options non renseignées apparaissent avec leur valeur
  vide par défaut. Ce n'est pas une erreur.
- **`# (1 unchanged attribute hidden)`** : Terraform masque les attributs sans valeur, ici `newer_than`.
- **`Changes to Outputs`** : les outputs aussi apparaissent dans le plan, en `(known after apply)`.
- **La note sur `-out`** : sans plan enregistré, `apply` **recalcule** un nouveau plan. Si quelque chose a changé
  entre-temps (un collègue, la console), le plan appliqué pourrait différer de celui qu'on a lu. En local, on relit
  le plan réaffiché par `apply` avant de taper `yes`. En CI, on utilise `-out`.

#### `terraform apply`

```bash
terraform apply
```
1. Terraform **recalcule le plan** et l'affiche.
2. Il demande `Enter a value:`. Il faut taper **`yes`** en entier (toute autre réponse annule).
3. Il **verrouille** le state, crée les ressources (en parallèle quand c'est possible), **écrit le state** dans le
   bucket, puis libère le verrou.
4. Il affiche `Apply complete! Resources: 2 added, 0 changed, 0 destroyed.` et les **outputs**.

💡 En CI, on enregistre le plan (`terraform plan -out=tfplan`), puis on applique **exactement** ce plan
(`terraform apply tfplan`), sans question. Ce qui a été relu est bien ce qui est appliqué.

#### ✅ Vérification
```bash
terraform output                    # les URI des deux dépôts
terraform state list                # les ressources gérées : les 2 dépôts
terraform plan                      # doit redonner "No changes" : le code et la réalité sont alignés
gcloud artifacts repositories describe opspilot-docker --location=europe-west1
```
Dans `describe`, les libellés doivent montrer `managed_by: terraform`.
Dans le bucket, `envs/dev/default.tfstate` a une **nouvelle version** (le versioning garde l'ancienne, vide).

**Ce que le bucket a montré après le premier apply** (`gcloud storage ls --all-versions -l gs://.../envs/dev/`)
```
   181  11:28:59  default.tfstate#...   ← state vide, créé par terraform init
  6492  13:47:19  default.tfstate#...   ← state après apply : les 2 dépôts (version actuelle)
   243  11:28:58  default.tflock#...    ← verrou posé par init
   256  11:30:51  default.tflock#...    ← verrou posé par le 1er plan
   256  13:41:08  default.tflock#...    ← verrou posé par le 2e plan
   257  13:46:43  default.tflock#...    ← verrou posé par apply
```
- **Le verrou est visible.** Chaque `init`, `plan` et `apply` crée un objet `default.tflock` (qui contient qui
  verrouille, quand et avec quelle opération), puis le **supprime** à la fin. Grâce au versioning, ces verrous
  supprimés restent en **versions non actuelles**. On voit ainsi l'historique de chaque opération Terraform.
- **`plan` n'écrit pas le state**, il le lit seulement. Seuls `init` (state vide) et `apply` ont créé des versions de
  `default.tfstate`.
- La **règle de cycle de vie** (`numNewerVersions: 10`) borne aussi les vieux verrous : au-delà de 10 versions plus
  récentes, ils sont purgés.
- **Verrou resté bloqué** (Terraform tué pendant un apply) : `Error acquiring the state lock`. Il faut d'abord
  vérifier que personne d'autre ne travaille, puis lancer `terraform force-unlock <LOCK_ID>`.

#### ⚠️ Pièges
- **`Error 409: already exists`** : un dépôt du même nom existe déjà (par ex. pas supprimé de la console). Il faut le
  supprimer, ou l'**importer**.
- **Diff perpétuel** : un `plan` qui propose toujours `~` sur la même valeur signale un format différent entre le
  code et l'API (par ex. `30d` contre `2592000s`).
- **Modifier `location` ou `format`** entraîne un `-/+` (remplacement), donc la perte des artefacts.
- **Ne plus modifier ces dépôts dans la console** : ce serait de la **dérive** (*drift*), que le prochain `plan`
  proposerait d'annuler.

💰 **Coût** : dépôts vides, donc 0 €.

**🎯 À retenir pour un entretien** : « Je lis toujours la ligne de résumé du plan et je cherche les destroy et
les remplacements avant d'appliquer. En CI, on applique le plan enregistré. Les options importantes (scan,
dry run) sont écrites explicitement, plutôt que laissées aux valeurs par défaut. »

---

## Journal des commandes : qui a fait quoi

Trace chronologique de **chaque action** du projet : qui l'a faite, où, pourquoi, et avec quel résultat.
Ce journal permet de **rejouer le projet de mémoire** et de distinguer ce que tu as fait toi-même de ce que Claude
a vérifié.

**Légende**
- **Qui** : 👤 **toi** (création ou modification de ressources, commandes interactives) ou 🤖 **Claude**
  (vérifications en lecture seule, documentation, commits Git locaux).
- **Où** : 🖥️ console GCP, ⌨️ PowerShell sur le PC, 💬 Claude Code (terminal Git Bash du PC), 📝 éditeur.
- **Type** : ✏️ **écriture** (crée ou modifie quelque chose) ou 👁️ **lecture** (consulte seulement).

### Sprint 0, étapes 1 à 2f (avant le 2026-12-22) : reconstitué

> ⚠️ Ces étapes n'ont pas été journalisées au moment où elles ont été faites. Cette partie est reconstituée à partir
> du carnet et de l'historique Git : le détail exact (console ou gcloud, qui a tapé quoi) n'a pas été noté.

| Étape | Qui | Action | Pourquoi | Résultat |
|---|---|---|---|---|
| 1 | 🤖 | squelette du monorepo (uv, ruff, mypy, pytest, docs, ADR), commit `1a05254` | base du projet | ✅ |
| 1 | 👤 | installation de gcloud et Terraform (`winget install ...`) | outillage local | ✅ |
| 2a | 👤 | `gcloud auth login` (navigateur) | identifiants de l'outil gcloud | ✅ compte actif |
| 2c | 👤 | création du projet `opspilot-dev-518111` et liaison au compte de facturation d'essai | conteneur isolé du projet | ✅ |
| 2d | 👤 | budget `opspilot-dev-budget` de 20 €, seuils 25/50/90/100 % réel et 100 % prévisionnel | garde-fou financier avant toute ressource | ✅ |
| 2e | 👤 | `gcloud config set run/region europe-west1` et `compute/region europe-west1` | région par défaut locale | ✅ |
| 2f | 🤖 | `gcloud config list`, `projects describe`, `billing projects describe`, `billing budgets list` | vérifier le projet, la facturation et le budget | ✅ |
| — | 🤖 | carnet `gcp.md`, commit `edd37c8` | support de révision | ✅ |

### Sprint 0, à partir du 2026-12-22 : journal détaillé

| # | Date | Étape | Qui | Où | Type | Commande / action | Pourquoi | Résultat |
|---|---|---|---|---|---|---|---|---|
| 1 | 12-22 | 2g | 🤖 | 💬 | 👁️ | `gcloud config get-value project` + `gcloud services list --enabled --filter=...` | voir quelles API du socle sont actives | projet `opspilot-dev-518111`, aucune des 5 API active |
| 2 | 12-22 | 2g | 👤 | 🖥️/⌨️ | ✏️ | activation de `cloudresourcemanager`, `iam`, `iamcredentials`, `sts`, `artifactregistry` | ouvrir les API dont Terraform, la WIF et la CI auront besoin | ✅ |
| 3 | 12-22 | 2g | 🤖 | 💬 | 👁️ | `gcloud services list --enabled --filter="config.name=(...)"` | vérifier l'activation | ✅ 5 API actives. Filtre corrigé (`:` partiel → `=` exact) |
| 4 | 12-22 | 2g | 🤖 | 💬 | ✏️ | `git commit` → `92166ef` | sauvegarder la fiche 2g | ✅ |
| 5 | 12-22 | 2h | 🤖 | 💬 | 👁️ | `gcloud auth list` + présence de `%APPDATA%\gcloud\application_default_credentials.json` | savoir si les ADC existent | gcloud connecté, ADC absentes |
| 6 | 12-22 | 2h | 👤 | ⌨️ | ✏️ | `gcloud auth application-default login` | créer les ADC pour Terraform et le SDK | ❌ `PSSecurityException` : scripts `.ps1` bloqués par l'Execution Policy |
| 7 | 12-22 | 2h | 👤 | ⌨️ | ✏️ | `gcloud.cmd auth application-default login` (2 essais) | contourner le blocage avec le lanceur `.cmd` | ❌ `cloud-platform scope is required but not consented` : case non cochée |
| 8 | 12-22 | 2h | 🤖 | 💬 | 👁️ | lecture de `%APPDATA%\gcloud\logs\2026.12.22\*.log` | trouver la vraie cause de l'échec | cause identifiée : consentement granulaire |
| 9 | 12-22 | 2h | 👤 | ⌨️ | ✏️ | `gcloud.cmd auth application-default login`, case Google Cloud cochée | créer les ADC | ✅ fichier ADC créé |
| 10 | 12-22 | 2h | 🤖 | 💬 | 👁️ | `gcloud auth application-default print-access-token > /dev/null` + lecture des champs `type` et `quota_project_id` | vérifier les ADC sans afficher le secret | ✅ `authorized_user`, projet de quota `opspilot-dev-518111` |
| 11 | 12-22 | 2h | 🤖 | 💬 | ✏️ | `git commit` → `4a72b13` | sauvegarder la fiche 2h | ✅ |
| 12 | 12-22 | 3a | 🤖 | 💬 | 👁️ | `gcloud storage buckets list` | vérifier que le bucket n'existe pas encore | aucun bucket |
| 13 | 12-22 | 3a | 👤 | 🖥️ | ✏️ | Cloud Storage → Créer : `opspilot-dev-518111-tfstate`, `europe-west1`, Standard, PAP, UBLA, versioning, sans HNS | stocker le state Terraform | ✅ |
| 14 | 12-22 | 3a | 🤖 | 💬 | 👁️ | `gcloud storage buckets describe gs://opspilot-dev-518111-tfstate --format=yaml(...)` | vérifier chaque option | ⚠️ 2 règles de cycle de vie ajoutées par la console, qui suppriment toutes les anciennes versions |
| 15 | 12-22 | 3a | 👤 | 🖥️ | ✏️ | bucket → Cycle de vie : 2 règles supprimées, ajout de « Supprimer l'objet si 10 versions plus récentes » | garder les 10 dernières versions du state | ✅ |
| 16 | 12-22 | 3a | 🤖 | 💬 | 👁️ | `gcloud storage buckets describe ... --format=yaml(versioning_enabled,soft_delete_policy,lifecycle_config)` | revérifier | ✅ `numNewerVersions: 10` |
| 17 | 12-22 | 3a | 🤖 | 💬 | ✏️ | `git commit` → `e566ea5` | sauvegarder la fiche 3a et la correction du coût dans `sprint-0.md` | ✅ |
| 18 | 12-22 | 3b | 🤖 | 💬 | 👁️ | `curl` sur l'API du Terraform Registry | connaître la dernière version du provider google | 8.12.0 |
| 19 | 12-22 | 3b | 👤 | 📝 | ✏️ | écriture de `versions.tf`, `backend.tf`, `variables.tf`, `terraform.tfvars`, `providers.tf` | configuration minimale de `envs/dev` | ✅ |
| 20 | 12-22 | 3b | 🤖 | 💬 | 👁️ | relecture + `terraform fmt -check -diff` | vérifier le contenu et le style | ✅ conforme (fins de ligne CRLF normalisées par `.gitattributes`) |
| 21 | 12-23 | 3b | 👤 | ⌨️ | ✏️ | `terraform init` (dans `infra/terraform/envs/dev`) | brancher le backend gcs, télécharger le provider, créer le lock file | ✅ provider 8.12.0, `envs/dev/default.tfstate` créé dans le bucket |
| 22 | 12-23 | 3b | 🤖 | 💬 | 👁️ | lecture de `.terraform.lock.hcl` et `.terraform/terraform.tfstate`, `gcloud storage ls -r gs://...`, `terraform validate`, `git status` | vérifier le résultat de l'init | ✅ config valide, `.terraform/` ignoré par Git |
| 23 | 12-23 | 3b | 👤 | ⌨️ | 👁️ | `terraform plan` | prouver que toute la chaîne fonctionne | ✅ `No changes. Your infrastructure matches the configuration.` |
| 24 | 12-23 | 3b | 🤖 | 💬 | ✏️ | `git rm .gitkeep` + `git commit` → `bff108c` (5 fichiers `.tf`/`.tfvars`, lock file, carnet) | sauvegarder l'étape 3b | ✅ CRLF convertis en LF par `.gitattributes` |
| 25 | 12-23 | 3c | 🤖 | 💬 | 👁️ | `gcloud artifacts repositories list --location=europe-west1` + état des API `containerscanning` / `ondemandscanning` | état initial avant la création manuelle | 0 dépôt, API de scan désactivées |
| 26 | 12-23 | 3c | 👤 | 🖥️ | ✏️ | Artifact Registry → Créer un dépôt : `opspilot-docker` (Docker, Standard, `europe-west1`, libellés, tags immuables, scan désactivé, 2 règles de nettoyage) et `opspilot-python` (Python, Standard, `europe-west1`, libellés) | apprendre la création dans la console | ✅ 2 dépôts créés |
| 27 | 12-23 | 3c | 🤖 | 💬 | 👁️ | `gcloud artifacts repositories list` + `describe opspilot-docker` / `opspilot-python` | vérifier chaque option | ✅ dans l'ensemble. ⚠️ règle Keep nommée `' keep-10-most-recent'` (espace) ; règle Delete en `TAGGED` au lieu de `ANY` ; Python en `cleanupPolicyDryRun: true` (défaut console) |
| 28 | 12-23 | 3c | 🤖 | 💬 | 👁️ | `gcloud projects get-iam-policy ... --filter="bindings.members~artifactregistry"` | voir le service agent apparu | ✅ `service-<NUMÉRO>@gcp-sa-artifactregistry...` avec `roles/artifactregistry.serviceAgent` |
| 29 | 12-23 | 3c | 👤 | — | — | **décision** : garder le dépôt Python (publication de `opspilot-common` par la CI) | démontrer la publication d'un paquet interne | ✅ |
| 30 | 12-23 | 3c | 👤 | 🖥️ | ✏️ | Artifact Registry → Dépôts → suppression de `opspilot-docker` et `opspilot-python` | repartir de zéro avant Terraform | ✅ |
| 31 | 12-23 | 3c | 🤖 | 💬 | 👁️ | `gcloud artifacts repositories list` + IAM du service agent | vérifier la suppression | ✅ 0 dépôt ; le service agent reste (lié au projet, pas aux dépôts) |
| 32 | 12-23 | 3c-bis | 🤖 | 💬 | 👁️ | `terraform providers schema -json` (schéma de `google_artifact_registry_repository`) | donner les noms d'arguments exacts du provider 8.12.0 | ✅ `vulnerability_scanning_config`, `registry_uri`, `deletion_policy`… |
| 33 | 12-23 | 3c-bis | 👤 | 📝 | ✏️ | écriture de `artifact_registry.tf` (2 dépôts) et `outputs.tf` (2 URI) | décrire les dépôts en code | ✅ |
| 34 | 12-23 | 3c-bis | 👤 | ⌨️ | 👁️ | `terraform plan` | voir ce que Terraform va créer | ✅ `Plan: 2 to add, 0 to change, 0 to destroy.` + libellé automatique `goog-terraform-provisioned` |
| 35 | 12-23 | 3c-bis | 🤖 | 💬 | 👁️ | `terraform fmt -check -diff` + `terraform validate` | relire le code | ✅ formaté et valide |
| 36 | 12-23 | 3c-bis | 👤 | ⌨️ | ✏️ | `terraform apply` → `yes` | **premier apply** : créer les 2 dépôts par Terraform | ✅ `2 added, 0 changed, 0 destroyed` |
| 37 | 12-23 | 3c-bis | 🤖 | 💬 | 👁️ | `terraform state list`, `terraform output`, `terraform plan -detailed-exitcode -lock=false` | vérifier le state, les outputs et l'absence de dérive | ✅ 2 ressources, 2 URI, plan sans changement (code 0) |
| 38 | 12-23 | 3c-bis | 🤖 | 💬 | 👁️ | `gcloud artifacts repositories describe` (×2) + `gcloud storage ls --all-versions -l gs://.../envs/dev/` | vérifier côté GCP et l'historique du state | ✅ options exactes, `managed_by: terraform` ; 2 versions du state (181 o → 6 492 o) et 4 verrous historisés |

---

## Glossaire

| Terme | Définition |
|---|---|
| **ADC** | *Application Default Credentials* : mécanisme par lequel les bibliothèques trouvent automatiquement des identifiants |
| **Billing Account** | Compte de facturation, qui peut payer plusieurs projets |
| **Project ID** | Identifiant unique au monde et définitif d'un projet |
| **Service account** | Identité non humaine (application, CI) à laquelle on donne des rôles IAM |
| **IAM** | *Identity and Access Management* : **qui** (principal) a **quel rôle** sur **quelle ressource** |
| **WIF** | *Workload Identity Federation* : permet à un système externe (GitHub Actions) d'obtenir des jetons GCP éphémères sans clé |
| **Scale-to-zero** | Le service s'éteint sans trafic, donc 0 € au repos (Cloud Run) |
| **Drift** | Écart entre l'infrastructure décrite dans le code et la réalité |
| **Landing zone** | Socle commun (projets, réseau, IAM, facturation) préparé par l'équipe plateforme |
| **API (activation)** | Un service GCP doit être activé dans un projet avant usage (`gcloud services enable`) |
| **Projet de quota** | Projet auquel sont imputés les quotas d'un appel d'API fait avec des identifiants utilisateur |
| **STS** | *Security Token Service* : échange un jeton externe contre un jeton Google (brique de la WIF) |
| **Service agent** | Service account géré par Google, créé à l'activation de certaines API |
| **Cloud Shell** | Terminal dans le navigateur (icône `>_` de la console) : VM temporaire avec gcloud, Terraform et 5 Go de disque persistant, gratuite |
| **Refresh token** | Secret de longue durée stocké dans le fichier ADC, échangé contre des jetons d'accès courts (environ 1 h) |
| **Impersonation** | Emprunter temporairement l'identité d'un service account (API `iamcredentials`), sans clé |
| **State Terraform** | Fichier JSON où Terraform note les ressources qu'il gère et leurs IDs : sa « mémoire » |
| **Backend** | Endroit où Terraform stocke son state (`local`, `gcs`, `s3`, `azurerm`…) |
| **GCS** | *Google Cloud Storage* ; nom du backend Terraform (`backend "gcs"`) et préfixe des chemins `gs://` |
| **Lock (verrou)** | Empêche deux `terraform apply` simultanés sur le même state |
| **Bucket** | Conteneur d'objets (fichiers) dans Cloud Storage, au nom unique au monde |
| **UBLA** | *Uniform bucket-level access* : droits gérés uniquement par IAM au niveau du bucket, sans ACL |
| **PAP** | *Public access prevention* : interdit de rendre un bucket public, même par erreur |
| **Object versioning** | Conserve les anciennes versions d'un objet à chaque écrasement ou suppression |
| **Soft delete** | Rétention des objets supprimés pendant une durée donnée (7 jours par défaut) |
| **HNS** | *Hierarchical namespace* : bucket avec de vrais dossiers (renommage atomique), pour data lakes et IA ; incompatible avec le versioning |
| **Provider** | Plugin Terraform qui traduit les ressources en appels d'API d'une plateforme (`hashicorp/google`) |
| **Module racine** | *Root module* : le dossier où l'on lance Terraform ; ses `.tf` forment la configuration |
| **HCL** | *HashiCorp Configuration Language* : langage déclaratif de Terraform |
| **Déclaratif** | On décrit le résultat voulu, l'outil calcule les étapes (opposé : impératif, un script d'étapes) |
| **Lock file** | `.terraform.lock.hcl` : versions exactes et empreintes des providers, à committer |
| **`~>`** | Contrainte de version « pessimiste » : seul le dernier chiffre indiqué peut augmenter |
| **Label** | « **Libellé** » dans la console FR. Étiquette `clé = valeur` sur une ressource GCP (facturation, tri) ; « tag » sur Azure et AWS |
| **Tag (GCP)** | *Resource Manager tag* : étiquette de **gouvernance** (conditions IAM, Organization Policies), à ne pas confondre avec un libellé |
| **Artefact** | Produit d'un build : image Docker, paquet Python (wheel), npm… |
| **Dépôt (repository)** | Conteneur d'artefacts d'un seul format, dans une région (Artifact Registry) |
| **Tag immuable** | Un tag d'image ne peut plus être réassigné à une autre image |
| **Cleanup policy** | Règle de nettoyage automatique des artefacts (Delete / Keep), avec mode simulation (*dry run*) |
| **goog-terraform-provisioned** | Libellé ajouté automatiquement par le provider google aux ressources créées par Terraform |
| **Output** | Valeur exposée par Terraform après `apply` (`terraform output`), lisible par la CI ou d'autres configs |
| **Interpolation** | `"${...}"` : insérer une valeur (variable, attribut) dans une chaîne |
| **Attribut calculé** | Valeur fournie par le provider après création (`registry_uri`) : se lit, ne s'écrit pas |
| **Diff perpétuel** | Un `plan` qui propose toujours la même modification, car le code et l'API n'écrivent pas la valeur de la même façon |
| **Drift (dérive)** | Écart entre le code et la réalité, souvent dû à une modification faite dans la console |
| **Import (Terraform)** | Faire adopter par Terraform une ressource créée hors de Terraform, sans la recréer |
| **Lifecycle (cycle de vie)** | Règles automatiques de GCS (supprimer, changer de classe) selon l'âge, le nombre de versions… |
| **Classe de stockage** | Standard, Nearline, Coldline, Archive : moins cher à stocker, plus cher à lire |
| **Moindre privilège** | N'accorder à une identité que les droits strictement nécessaires à sa tâche |

---

## Équivalences GCP ↔ Azure ↔ AWS

| Concept | GCP | Azure | AWS |
|---|---|---|---|
| Conteneur d'isolation | Projet | Resource Group / Subscription | Account |
| Facturation | Billing Account | Billing Account / Subscription | Payer Account |
| Budget | Budgets & alerts | Cost Management budgets | AWS Budgets |
| CLI | gcloud | az | aws |
| Identité applicative | Service account | Managed Identity / Service Principal | IAM Role |
| Identifiants par défaut | ADC | DefaultAzureCredential | Default credential provider chain |
| Activer un service | `gcloud services enable` | `az provider register` | — (actif d'office) |
| Stockage objet | Cloud Storage (bucket) | Blob Storage (Storage Account + container) | S3 (bucket) |
| Stockage fichier (NFS/SMB) | Filestore | Azure Files | EFS (NFS), FSx (SMB…) |
| Stockage bloc | Persistent Disk / Hyperdisk | Managed Disks | EBS |
| Backend Terraform distant | `gcs` | `azurerm` | `s3` |
| Provider Terraform | `hashicorp/google` | `hashicorp/azurerm` | `hashicorp/aws` |
| IaC native | Infrastructure Manager (Terraform managé) | Bicep / ARM | CloudFormation / CDK |
| Étiquettes de ressources | Labels | Tags | Tags |
| Registre d'images Docker | Artifact Registry (format Docker) | Azure Container Registry (ACR) | ECR |
| Dépôt de paquets (Python, npm…) | Artifact Registry (format Python…) | Azure Artifacts | CodeArtifact |
| Blocage de l'accès public | Public access prevention | `allowBlobPublicAccess = false` | S3 Block Public Access |

*(Ce tableau sera complété à chaque nouveau service.)*

---

## Aide-mémoire des commandes

```bash
# --- Auth & config ---
gcloud auth login
gcloud auth application-default login                      # ADC pour le code / Terraform
gcloud auth application-default set-quota-project <PROJECT_ID>
gcloud auth application-default print-access-token > /dev/null && echo "ADC OK"
gcloud auth application-default revoke                     # supprimer les ADC
gcloud auth list                              # comptes connectés
gcloud config list
gcloud config set project <PROJECT_ID>
gcloud config set run/region europe-west1
gcloud config get run/region                  # lire une valeur par défaut

# --- Projets & facturation ---
gcloud projects list
gcloud projects describe <PROJECT_ID>
gcloud billing accounts list
gcloud billing projects link <PROJECT_ID> --billing-account=<ID>
gcloud billing projects describe <PROJECT_ID>
gcloud billing budgets list --billing-account=<ID> --billing-project=<PROJECT_ID>

# --- API ---
gcloud services list --enabled                # API actives du projet
gcloud services enable <API> [<API>...]       # activer
gcloud services disable <API>                 # ⚠️ peut supprimer des ressources

# --- Cloud Storage ---
gcloud storage buckets list                                   # buckets du projet
gcloud storage buckets create gs://<NOM> --location=<REGION> --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update gs://<NOM> --versioning         # activer le versioning
gcloud storage buckets describe gs://<NOM>                    # configuration
gcloud storage ls gs://<NOM>                                  # objets
gcloud storage ls --all-versions gs://<NOM>/**                # objets + anciennes versions

# --- Terraform ---
terraform init                    # prépare le dossier : backend + téléchargement des providers + lock file
terraform fmt [-check]            # formater (ou vérifier le format)
terraform validate                # vérifier la syntaxe, sans appel à GCP
terraform plan                    # afficher l'écart code / réalité
terraform apply                   # appliquer (après confirmation "yes")
terraform state list              # ressources gérées par ce state
terraform output                  # valeurs des outputs
terraform plan -detailed-exitcode # code retour : 0 = rien à faire, 2 = changements, 1 = erreur (utile en CI)
terraform force-unlock <LOCK_ID>  # ⚠️ libérer un verrou bloqué, si personne d'autre ne travaille
terraform providers lock -platform=windows_amd64 -platform=linux_amd64   # lock file multi-OS
```
