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
  - [3d. Le service account deployer](#3d-le-service-account-deployer)
  - [3d-bis. Le deployer en Terraform](#3d-bis-le-deployer-en-terraform)
  - [Checklist de sécurité avant publication GitHub](#-avant-de-publier-un-repo-dinfra-sur-github--checklist-de-sécurité)
  - [Publication sur GitHub](#-publication-sur-github-2026-12-24)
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

**🎯 À retenir pour un entretien (plan / apply)** : « Je lis toujours la ligne de résumé du plan et je cherche les destroy et
les remplacements avant d'appliquer. En CI, on applique le plan enregistré. Les options importantes (scan,
dry run) sont écrites explicitement, plutôt que laissées aux valeurs par défaut. »

---

### 3d. Le service account *deployer*

**Démarche** : comme pour 3c, d'abord **à la main dans la console**, puis inspection, suppression, et enfin
**Terraform** (3d-bis).

#### IAM en 4 notions

IAM répond à une seule question : **QUI** peut faire **QUOI** sur **QUELLE ressource** ?

```
  QUI (principal)              QUOI (rôle = paquet de permissions)        OÙ (ressource)
  user:toi@gmail.com     ──►   roles/owner                          ──►   projet opspilot-dev-518111
  serviceAccount:deployer ──►  roles/artifactregistry.writer        ──►   dépôt opspilot-docker uniquement
        └──────────────── une « liaison » (binding) dans la politique IAM de la ressource ─────────────┘
```

1. **Principal** : une identité. Un **utilisateur** (`user:`), un **groupe** (`group:`), un **service account**
   (`serviceAccount:`), ou une identité externe fédérée (`principalSet:`, pour la WIF en 3e).
2. **Permission** : une action précise, par ex. `artifactregistry.repositories.uploadArtifacts`. On ne les donne
   jamais une par une.
3. **Rôle** : un **paquet de permissions**.
   - **De base** (*basic*) : `Owner`, `Editor`, `Viewer`. **Beaucoup trop larges** : `Editor` peut modifier presque
     tout le projet. À éviter pour une application ou la CI.
   - **Prédéfinis** (*predefined*), gérés par Google et taillés par service : `roles/artifactregistry.writer`,
     `roles/run.developer`… C'est **le bon choix** dans la grande majorité des cas.
   - **Personnalisés** (*custom*) : une liste de permissions choisie à la main, quand aucun rôle prédéfini ne convient.
4. **Politique IAM** (*IAM policy*) : la liste des liaisons « principal + rôle » **attachée à une ressource**.

**L'héritage** : une politique posée sur un **projet** s'applique à **toutes** ses ressources. Posée sur **une
ressource** (un dépôt, un bucket), elle ne vaut **que** pour celle-ci.

```
Organisation ─► Dossier ─► Projet ─► Ressource (dépôt, bucket…)
   les droits descendent ────────────────────────►  (jamais l'inverse)
```

#### Qu'est-ce qu'un service account ?

Un **compte pour un programme**, pas pour une personne. La CI, un service Cloud Run ou un script l'utilisent pour
appeler les API GCP.

| | Compte utilisateur (toi) | Service account |
|---|---|---|
| Pour | une personne | un programme (CI, Cloud Run, job) |
| Connexion | navigateur, mot de passe, 2FA | **pas de mot de passe** : jetons courts obtenus par *impersonation*, WIF ou le serveur de métadonnées |
| Adresse | `toi@gmail.com` | `opspilot-deployer@opspilot-dev-518111.iam.gserviceaccount.com` |
| Droits ici | `Owner` (tout) | le **strict nécessaire** |

**Un service account est à la fois une identité ET une ressource :**
- **identité** : on lui **donne** des rôles (« le deployer peut écrire dans le dépôt ») ;
- **ressource** : on contrôle **qui peut l'utiliser**. Par exemple `roles/iam.workloadIdentityUser` permettra à la
  CI GitHub, via la WIF, de « devenir » le deployer (étape 3e). D'autres rôles du même type : `roles/iam.serviceAccountUser`
  (attacher le SA à un service Cloud Run) et `roles/iam.serviceAccountTokenCreator` (créer des jetons pour lui).

#### 🚚 Le *deployer*, concrètement, dans OpsPilot

**Le deployer est l'identité du pipeline CI/CD**, c'est-à-dire de GitHub Actions quand il agit sur GCP. Le mot
« deployer » est une **convention de nommage** (on voit aussi `ci`, `github-actions`, `cicd`). Il désigne celui qui
**livre** le code dans GCP, pas celui qui l'**exécute**.

```
Tu fais un merge sur main
        │
        ▼
GitHub Actions ──(jeton OIDC)──► WIF ──► devient « opspilot-deployer » (jeton ~1 h)
        │
        ├─ Sprint 0 : prouve qu'il sait s'authentifier (critère de fin du sprint)
        ├─ Sprint 1+ : docker push des images     ──► opspilot-docker
        │              publie opspilot-common      ──► opspilot-python
        ├─ plus tard : déploie la nouvelle image   ──► Cloud Run
        └─ plus tard : terraform apply             ──► l'infra (state dans le bucket)
```

**Deployer ≠ identité d'exécution.** Le deployer **installe** le service *ingestion* sur Cloud Run, mais le service
**tourne** ensuite avec **son propre** SA (`opspilot-ingestion`). C'est comme un livreur qui installe une machine dans
un bureau : il repart ensuite, et la machine fonctionne avec son propre badge.

**Ses droits grandiront avec les besoins réels, sprint après sprint :**

| Quand | Besoin | Rôle à ajouter |
|---|---|---|
| **Sprint 0 (maintenant)** | pousser des images, publier un paquet | `artifactregistry.writer` **sur les 2 dépôts** |
| Déploiement Cloud Run | créer de nouvelles révisions | `roles/run.developer`, + `roles/iam.serviceAccountUser` **sur le SA d'exécution** de chaque service (pour avoir le droit de le lui attacher) |
| `terraform apply` en CI | lire et écrire le state, gérer l'infra | `storage.objectUser` sur le **bucket du state**, + les rôles des ressources gérées |

⚠️ Le dernier cas est le plus sensible : un `apply` en CI exige des droits larges. Une pratique courante consiste à
**séparer** un SA *planner* en lecture seule (le `plan` des pull requests) d'un SA *applier* (l'`apply` sur `main`, protégé
par une validation). On tranchera au moment venu.

#### 🪪 Pourquoi créer un service account ? L'analogie du badge

Imagine un immeuble de bureaux :
- les **portes** sont les **ressources** (un bucket, un dépôt) ;
- chaque porte a une **liste d'accès** : sa **politique IAM** (« badge X peut entrer ») ;
- chaque personne a un **badge personnel** : ton compte Google ;
- un **robot de livraison** (la CI, un service Cloud Run) n'est personne. Pour l'inscrire sur une liste d'accès, il
  lui faut **son propre badge** : c'est le **service account**.

**On ne donne pas son badge personnel au robot.** Sans SA, la CI devrait utiliser **ton** compte : il faudrait
stocker tes identifiants dans GitHub, et la CI serait **Owner de tout** le projet. Avec un SA, le robot a son badge
à lui, qui n'ouvre **que** les portes prévues.

**Les droits ne se définissent pas à la création de la ressource.** Créer un bucket ne demande pas « qui pourra y
écrire ? ». Les options d'accès à la création (accès uniforme, blocage de l'accès public) définissent **comment**
les droits fonctionnent, pas **qui** les a. Au départ, seuls ceux qui ont déjà un rôle au niveau du **projet** y ont
accès, par héritage (toi, en `Owner`). On ajoute ensuite des liaisons dans l'onglet **Autorisations** de la
ressource, ou au niveau du projet.

**La règle pour savoir si un SA est nécessaire :**

| Qui doit accéder ? | Que fait-on ? | SA nécessaire ? |
|---|---|---|
| **Une personne** (toi, un collègue) | on donne le rôle à son compte (`user:`) ou à un groupe (`group:`) | ❌ non |
| **Un programme** (CI, Cloud Run, script planifié) | on crée un SA, puis on donne le rôle au SA (`serviceAccount:`) | ✅ oui |

**Exemple OpsPilot (Sprint 1)** : le service *ingestion* doit écrire des fichiers dans un bucket de données.
1. On crée le bucket `opspilot-dev-518111-raw` : la **porte**.
2. On crée le SA `opspilot-ingestion` : le **badge** du service.
3. Dans **Autorisations** du bucket, on ajoute `opspilot-ingestion` avec le rôle **Créateur des objets de l'espace
   de stockage** (`roles/storage.objectCreator`) : l'inscription sur la liste d'accès.
4. On **attache** le SA au service Cloud Run : le robot porte son badge.

Ainsi, *ingestion* peut **déposer** des fichiers dans **ce** bucket, sans pouvoir les supprimer et sans toucher au
bucket du state.

#### 🧩 Résumé : les 3 pièces d'une autorisation

Chaque service GCP a **une fonction** (Artifact Registry stocke des artefacts). Pour qu'un **appelant** (la CI) y fasse
une action (pousser une image), le service **vérifie une autorisation**. Elle se compose de **trois pièces** :

| Pièce | Question | Dans notre cas | Badge |
|---|---|---|---|
| **Identité** (principal) | **qui** appelle ? | le SA `opspilot-deployer` | le badge |
| **Rôle** | **quoi** a-t-il le droit de faire ? | `roles/artifactregistry.writer` | les portes qu'il ouvre |
| **Liaison** sur la ressource | **où** ? | dans la politique IAM du dépôt `opspilot-docker` | l'inscription sur la liste d'accès de la porte |

⚠️ **Le SA seul n'autorise rien.** Un SA tout juste créé ne peut **rien faire** : c'est un badge vierge. L'autorisation,
c'est la **liaison** « ce SA + ce rôle, sur cette ressource ».

**Deux vérifications successives à chaque appel d'API :**
1. **Authentification** (*authentication*, *AuthN*) : « **qui es-tu ?** ». L'appelant présente un jeton prouvant qu'il
   est `opspilot-deployer` (obtenu via la WIF en 3e).
2. **Autorisation** (*authorization*, *AuthZ*) : « **as-tu le droit ?** ». Le service consulte la politique IAM de la
   ressource (et celles héritées du projet) : y a-t-il une liaison qui donne cette permission à cette identité ?
   Sinon : `403 PERMISSION_DENIED`.

```
CI ──« je suis opspilot-deployer » + jeton──► Artifact Registry
                                              1. AuthN : jeton valide ?                    ✅
                                              2. AuthZ : politique du dépôt opspilot-docker :
                                                 deployer → artifactregistry.writer ?      ✅ → image acceptée
```

Les identités ne sont pas toutes des SA : pour une **personne**, la même mécanique s'applique avec `user:` à la place
de `serviceAccount:`.

#### Combien de service accounts ? Un par **identité**, pas par projet

La bonne question n'est pas « combien de projets ? », mais « **combien d'acteurs différents, avec des besoins
différents ?** ». Un SA par **charge de travail** (*workload*) :

| SA (prévu) | Qui l'utilise | Ses droits |
|---|---|---|
| `opspilot-deployer` | la CI GitHub | écrire dans les dépôts (puis déployer) |
| `opspilot-ingestion` (Sprint 1+) | le service Cloud Run *ingestion* | écrire dans le bucket de données, BigQuery |
| `opspilot-ml` (plus tard) | le service *ml* | lire BigQuery, appeler Vertex AI |
| `opspilot-agent` (plus tard) | le service *agent* | Firestore, Vertex AI (Gemini) |

**Pourquoi pas un seul SA pour tout ?** Il cumulerait tous les droits : une faille dans *agent* donnerait alors accès
à l'écriture des données d'*ingestion*, et les logs ne diraient plus **quel** service a fait **quoi**.

**Et entre projets ?** En général, un deployer **par environnement** : celui de `dev` ne doit rien pouvoir faire en
`prod`. (Variante en grande entreprise : un SA de CI central dans un projet « cicd », qui reçoit des rôles dans chaque
projet.)

#### Pourquoi ne pas donner les droits « directement » ?

**1. Les droits SONT posés sur les ressources.** Une politique IAM est toujours **attachée à une ressource** (ici, à
chaque dépôt). Mais une liaison a deux côtés : la ressource (**où**) et un principal (**qui**). Le service account
n'est pas une alternative à la ressource : il est **le « qui »**.

**2. Peut-on se passer du SA et donner les droits directement à GitHub ?** **Oui, c'est possible**, et Google le
recommande même quand c'est supporté. Avec la WIF, on peut accorder un rôle directement à l'identité fédérée du repo :
```
principalSet://iam.googleapis.com/projects/<NUMÉRO>/locations/global/workloadIdentityPools/<POOL>/attribute.repository/<owner>/<repo>
```
C'est ce qu'on appelle l'**accès direct aux ressources** (*direct resource access*), par opposition à
l'**impersonation d'un SA**.

| | Accès direct (rôles donnés au `principalSet` GitHub) | Impersonation d'un SA (notre choix) |
|---|---|---|
| Pièces | pool + provider WIF | pool + provider WIF + **SA** + `workloadIdentityUser` |
| Logs d'audit | identité fédérée longue et peu lisible | `opspilot-deployer@...`, clair |
| Compatibilité | quelques services et outils ne supportent pas les identités fédérées | **tout** accepte un SA |
| Révocation, réutilisation | droits éparpillés sur chaque ressource, pour chaque source | **un seul point** : retirer `workloadIdentityUser`. Une autre source (GitLab, un job) peut utiliser le même SA |
| Usage en entreprise | plus récent | modèle **le plus répandu** |

**Notre choix : le SA *deployer*.** Il est lisible dans les logs, compatible partout et standard en entreprise.
L'accès direct est une option moderne, bonne à connaître et à mentionner en entretien.

**3. Pour ce qui tourne DANS GCP** (Cloud Run, Cloud Functions, VM), un SA est **obligatoire** : c'est l'identité
attachée au service, qu'il récupère via le serveur de métadonnées.

#### Le moindre privilège appliqué au deployer

**Que doit faire la CI au Sprint 0 ?** Pousser des **images Docker** et publier le **paquet Python**. Rien d'autre :
le Sprint 0 ne déploie pas encore sur Cloud Run, et la CI ne fait que `terraform fmt` et `validate`, sans accès à GCP.

| Rôle | Où | Pourquoi |
|---|---|---|
| `roles/artifactregistry.writer` (*Rédacteur Artifact Registry*) | **dépôt `opspilot-docker` uniquement** | pousser et tirer les images |
| `roles/artifactregistry.writer` | **dépôt `opspilot-python` uniquement** | publier `opspilot-common` |

**Pourquoi au niveau du dépôt, et pas du projet ?** Avec le rôle sur le **projet**, le deployer pourrait écrire
dans **tous** les dépôts présents et futurs. Sur le **dépôt**, il ne peut écrire que là où c'est prévu. Si la CI était
compromise, les dégâts resteraient limités à ces deux dépôts.

**Les rôles s'ajouteront au fil des sprints**, quand un besoin réel apparaîtra (déployer sur Cloud Run, lire le state
pour un `plan` en CI…). On n'accorde **jamais** un droit « au cas où ».

#### Jamais de clé JSON

L'onglet **Clés** d'un service account permet de télécharger une **clé JSON**. C'est un mot de passe permanent,
valable jusqu'à sa suppression manuelle. C'est la **cause n°1 des fuites** sur GCP : une clé oubliée dans un repo, un
log ou un poste. **On n'en crée aucune.** La CI obtiendra des jetons valables environ 1 h par la **WIF** (3e).
En entreprise, une *Organization Policy* (`iam.disableServiceAccountKeyCreation`) interdit souvent d'en créer.

#### 🖥️ Console : créer le service account

☰ → **IAM et administration** → **Comptes de service** → **Créer un compte de service**
1. **Nom du compte de service** : `OpsPilot deployer`
2. **ID du compte de service** : `opspilot-deployer` (rempli automatiquement, à vérifier). L'adresse devient
   `opspilot-deployer@opspilot-dev-518111.iam.gserviceaccount.com`.
3. **Description** : `Identity used by the GitHub Actions CI to publish artifacts (dev).`
4. **Créer et continuer**
5. **Autoriser ce compte de service à accéder au projet** (rôles **au niveau du projet**) : **ne rien ajouter**.
   C'est le moindre privilège : les rôles seront donnés sur les dépôts.
6. **Accorder aux utilisateurs l'accès à ce compte de service** : **ne rien ajouter**.
7. **OK**

**Puis donner le rôle sur chaque dépôt** :
☰ → **Artifact Registry** → **Dépôts** → cocher `opspilot-docker` → panneau **Autorisations** (bouton
**Afficher le panneau d'informations** si besoin) → **Ajouter un compte principal**
- **Nouveaux comptes principaux** : `opspilot-deployer@opspilot-dev-518111.iam.gserviceaccount.com`
- **Rôle** : **Artifact Registry** → **Rédacteur Artifact Registry** (*Artifact Registry Writer*)
- **Enregistrer**

Recommencer pour `opspilot-python`.

> ℹ️ Les dépôts sont gérés par Terraform, mais leurs **autorisations** n'en font pas partie : la ressource
> `google_artifact_registry_repository` ne décrit pas l'IAM. Ce changement manuel ne crée donc **pas** de dérive
> sur les dépôts. On le retirera de toute façon avant de tout recréer avec Terraform.

#### ⌨️ gcloud (équivalent, pour référence)

```bash
gcloud iam service-accounts create opspilot-deployer \
  --display-name="OpsPilot deployer" \
  --description="Identity used by the GitHub Actions CI to publish artifacts (dev)."

gcloud artifacts repositories add-iam-policy-binding opspilot-docker --location=europe-west1 \
  --member="serviceAccount:opspilot-deployer@opspilot-dev-518111.iam.gserviceaccount.com" \
  --role="roles/artifactregistry.writer"
# idem pour opspilot-python
```

#### ✅ Vérification
```bash
gcloud iam service-accounts describe opspilot-deployer@opspilot-dev-518111.iam.gserviceaccount.com
gcloud iam service-accounts keys list --iam-account=opspilot-deployer@opspilot-dev-518111.iam.gserviceaccount.com --managed-by=user
gcloud artifacts repositories get-iam-policy opspilot-docker --location=europe-west1
gcloud projects get-iam-policy opspilot-dev-518111 --flatten="bindings[].members" --filter="bindings.members~opspilot-deployer"
```
Résultat attendu : le SA existe, **aucune clé gérée par l'utilisateur**, le rôle `artifactregistry.writer` sur
**chaque dépôt**, et **aucun** rôle au niveau du projet.

**Ce que la vérification a montré** (création console du 2026-12-23)
- `describe` → `email`, `displayName`, `description` et un **`uniqueId`** numérique : l'identifiant interne qui
  rend ce SA unique, même si on en recrée un du même nom.
- `keys list --managed-by=user` → `Listed 0 items` : **aucune clé**. (Google gère en interne ses propres clés
  système, invisibles avec ce filtre, et elles ne sont jamais téléchargeables.)
- `gcloud iam service-accounts get-iam-policy` → seulement `etag: ACAB`, c'est-à-dire une **politique vide** :
  personne n'a encore reçu de rôle **SUR** le SA. C'est la face « ressource » du SA, qu'on remplira en 3e (WIF).
- `artifacts repositories get-iam-policy` → sur **chaque** dépôt, une liaison
  `roles/artifactregistry.writer` → `serviceAccount:opspilot-deployer@...`.
- IAM du projet → **aucun** rôle pour le deployer.

**Dans la console**, l'onglet **Autorisations** du dépôt montre la liaison. La page **IAM** du projet **ne la montre
pas**, puisqu'elle est posée sur le dépôt et non sur le projet. Pour une vue d'ensemble, on utilise l'outil
**Policy Analyzer** (IAM → Analyseur de stratégies).

#### 🗑️ Supprimer (avant Terraform) : dans le bon ordre

1. **Retirer les liaisons** sur les deux dépôts : onglet **Autorisations** → supprimer le compte principal.
2. **Puis supprimer le service account** : Comptes de service → `opspilot-deployer` → **Supprimer**.

⚠️ **Pourquoi cet ordre ?** Un service account a un **identifiant unique interne** (`uniqueId`). Si on le supprime en
laissant ses liaisons, elles deviennent `deleted:serviceAccount:opspilot-deployer@...?uid=1234…`. Un nouveau SA
**du même nom** sera une **autre identité** : il n'hérite **pas** de ces droits, et les liaisons orphelines
encombrent les politiques. Un SA supprimé reste **restaurable pendant 30 jours** (`gcloud iam service-accounts undelete`).

#### ⚠️ Pièges
- **Donner `Editor` à la CI « pour que ça marche »** : c'est l'erreur la plus courante, et la plus dangereuse.
- **Créer une clé JSON** « juste pour tester » : elle finit toujours par traîner quelque part.
- **Confondre les deux faces du SA** : *donner un rôle au SA* (ce qu'il peut faire) et *donner un rôle SUR le SA*
  (qui peut l'utiliser) sont deux choses différentes, sur deux pages différentes de la console.
- **Délai de propagation** : une modification IAM peut prendre **de quelques secondes à quelques minutes** pour
  s'appliquer partout.
- **Limite** : 100 service accounts par projet par défaut.

💰 **Coût** : gratuit (service accounts, rôles et politiques IAM).

**🎯 À retenir pour un entretien** : « La CI a son propre service account, sans clé, avec des rôles prédéfinis
donnés au niveau de la ressource plutôt que du projet, ajoutés seulement quand un besoin réel apparaît. Jamais
Owner ni Editor pour une machine. »

**Équivalences** : sur Azure, une **Managed Identity** (ou un **Service Principal**) avec des **role assignments**
à un *scope* (Subscription → Resource Group → ressource). Sur AWS, un **IAM Role** avec des **policies**.

#### 🔁 Le service account vu depuis AWS

**L'équivalent d'un service account sur AWS est un IAM Role**, et surtout **pas un IAM User**.

| GCP | AWS | Commentaire |
|---|---|---|
| **Service account** | **IAM Role** | une identité **sans mot de passe**, que l'on « endosse » pour obtenir des jetons temporaires |
| Clé JSON de SA (à éviter) | **IAM User + access keys** (à éviter) | identifiants permanents, cause classique de fuites |
| Qui peut utiliser le SA (`workloadIdentityUser`, `serviceAccountTokenCreator`) | **trust policy** du rôle (*qui peut faire `sts:AssumeRole`*) | la face « ressource » du SA = la politique de confiance du rôle |
| **Rôle** GCP (paquet de permissions), par ex. `roles/artifactregistry.writer` | **Policy** (document JSON de permissions), par ex. `AmazonEC2ContainerRegistryPowerUser` | ⚠️ **piège de vocabulaire** : un *rôle* AWS est une **identité**, un *rôle* GCP est un **paquet de permissions** |
| Rôle **prédéfini** | **AWS managed policy** | maintenu par le fournisseur |
| Rôle **personnalisé** | **customer managed policy** | écrit soi-même |
| Politique IAM **sur la ressource** (dépôt, bucket) | **resource-based policy** (bucket policy S3, repository policy ECR) | |
| SA **attaché** à Cloud Run | **execution / task role** d'une Lambda ou d'une tâche ECS | l'identité du service qui tourne |
| Serveur de métadonnées | Instance Metadata Service (IMDS) / endpoint de credentials ECS | fournit les jetons au service |
| WIF (pool + provider OIDC + STS) | **IAM OIDC identity provider** + `sts:AssumeRoleWithWebIdentity` | même principe : jeton GitHub échangé contre des identifiants temporaires |

**La grande différence de philosophie : où sont écrits les droits ?**
- **GCP** : les droits sont surtout écrits **sur la ressource** (« sur ce dépôt, le deployer est rédacteur »). Pour
  savoir tout ce qu'un SA peut faire, il faut chercher dans toutes les politiques (d'où *Policy Analyzer*).
- **AWS** : les droits sont surtout écrits **sur l'identité** (une policy attachée au rôle : « ce rôle peut faire
  `ecr:PutImage` sur tel dépôt »). Les *resource-based policies* existent, mais en complément.

**Le deployer OpsPilot traduit en AWS**
```
IAM Role "opspilot-deployer"
 ├── trust policy       : le provider OIDC token.actions.githubusercontent.com peut l'endosser,
 │                        seulement si sub = "repo:<owner>/<repo>:*"               (≈ WIF + workloadIdentityUser)
 └── permissions policy : ecr:PutImage, ecr:InitiateLayerUpload… sur arn:aws:ecr:…:repository/opspilot-docker
                                                                                  (≈ artifactregistry.writer sur le dépôt)
```

**Côté Azure** (pour compléter) : une **User-assigned Managed Identity** (ou un Service Principal) avec une
**federated credential** GitHub, et un **role assignment** `AcrPush` au *scope* du registre ACR.

---

### 3d-bis. Le deployer en Terraform

#### ⚠️ Les 3 façons d'écrire l'IAM dans Terraform

Pour chaque ressource qui a une politique IAM, le provider google propose **trois variantes**. C'est **un des pièges
les plus dangereux** de Terraform sur GCP.

| Ressource | Ce qu'elle gère | Ce qu'elle fait aux droits **non déclarés** | Risque |
|---|---|---|---|
| `..._iam_policy` | **toute** la politique de la ressource | **supprimés** | 🔴 peut retirer des droits ajoutés par d'autres, y compris ceux de Google (service agents). Sur un **projet**, peut retirer ton propre accès `Owner` |
| `..._iam_binding` | **tous les membres d'un rôle** donné | membres de **ce rôle** non déclarés → **supprimés** | 🟠 écrase les membres ajoutés ailleurs pour ce rôle |
| `..._iam_member` | **une seule** liaison (un rôle + un membre) | **ignorés** | 🟢 n'ajoute ou ne retire que ce qu'elle déclare |

- *Authoritative* (« fait autorité ») = Terraform impose **la liste complète** : c'est le cas de `_policy` et `_binding`.
- *Non-authoritative* = Terraform gère **sa ligne**, sans toucher aux autres : c'est le cas de `_member`.

**Règle : utiliser `_iam_member` par défaut.** Ne **jamais mélanger** `_policy` ou `_binding` avec `_member` sur la
même ressource et le même rôle : ils se corrigeraient mutuellement à chaque `apply`.

#### Fichier `iam.tf`

```hcl
# Identity used by the GitHub Actions CI (through Workload Identity Federation, step 3e).
resource "google_service_account" "deployer" {
  account_id   = "opspilot-deployer"
  display_name = "OpsPilot deployer"
  description  = "Identity used by the GitHub Actions CI to publish artifacts (${var.environment})."
}

# Least privilege: write access on each repository only, no project-level role.
resource "google_artifact_registry_repository_iam_member" "deployer_docker_writer" {
  location   = google_artifact_registry_repository.docker.location
  repository = google_artifact_registry_repository.docker.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.deployer.member
}

resource "google_artifact_registry_repository_iam_member" "deployer_python_writer" {
  location   = google_artifact_registry_repository.python.location
  repository = google_artifact_registry_repository.python.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.deployer.member
}
```

**Les points à comprendre**
- **`account_id`** : la partie avant le `@` de l'e-mail. L'adresse complète est **calculée** :
  `google_service_account.deployer.email`.
- **`.member`** : attribut calculé qui vaut directement `serviceAccount:opspilot-deployer@...`. Pas besoin d'écrire
  `"serviceAccount:${google_service_account.deployer.email}"`, même si les deux formes fonctionnent.
- **Les références créent l'ordre** : la liaison référence `google_service_account.deployer.member` et
  `google_artifact_registry_repository.docker.name`. Terraform en déduit qu'il doit **d'abord** créer le SA (et les
  dépôts), **puis** les liaisons. C'est une **dépendance implicite**. On ne précise jamais l'ordre à la main, sauf cas
  rare (`depends_on`).
- **Pas de libellés** : un service account **ne supporte pas** les libellés. `default_labels` ne s'y applique pas,
  et ce n'est pas une erreur.
- **Deux blocs presque identiques** : plus tard, on pourra les factoriser avec **`for_each`** (une boucle sur une liste
  de dépôts). Pour l'instant, la version explicite est plus lisible.

#### Ajout dans `outputs.tf`

```hcl
output "deployer_service_account_email" {
  description = "Email of the CI deployer service account (used by the WIF setup and the GitHub workflow)."
  value       = google_service_account.deployer.email
}
```

#### Plan attendu

`Plan: 3 to add, 0 to change, 0 to destroy.` : le SA, puis les 2 liaisons. Les 2 dépôts existants ne doivent
**pas** apparaître (aucun `~`). Si c'était le cas, ce serait une **dérive**.

**Observé sur OpsPilot** : l'output `deployer_service_account_email` affiche **déjà** sa valeur dans le plan
(`opspilot-deployer@opspilot-dev-518111.iam.gserviceaccount.com`), et non `(known after apply)`. C'est parce que
l'e-mail d'un SA est **prévisible** : `<account_id>@<project_id>.iam.gserviceaccount.com`. Le provider le calcule
avant la création. À l'inverse, le `unique_id` reste `(known after apply)`, car seul Google l'attribue.

#### ✅ Vérification après apply
```bash
terraform state list                       # 2 dépôts + 1 SA + 2 liaisons
terraform output deployer_service_account_email
gcloud artifacts repositories get-iam-policy opspilot-docker --location=europe-west1
gcloud iam service-accounts keys list --iam-account=<EMAIL> --managed-by=user   # toujours 0 clé
```

#### ⚠️ Pièges
- **`_iam_policy` sur le projet** : le moyen le plus rapide de se retirer son propre accès. À ne jamais utiliser sans
  avoir mesuré les conséquences.
- **Délai de propagation** : juste après la création d'un SA, une liaison peut échouer avec « service account does
  not exist ». Le provider réessaie automatiquement. Si l'erreur persiste, relancer `apply`.
- **Recréer un SA** (par ex. changement d'`account_id`, qui force un remplacement `-/+`) donne un **nouveau
  `unique_id`**. Terraform recrée aussi les liaisons qui le référencent : c'est l'avantage des références.

💰 **Coût** : gratuit.

**🎯 À retenir pour un entretien** : « Pour l'IAM en Terraform, j'utilise `_iam_member`, non authoritative, par défaut.
`_iam_binding` et `_iam_policy` imposent la liste complète et peuvent retirer des droits gérés ailleurs, voire son
propre accès. Je ne les mélange jamais sur la même ressource. »

---

### 🔐 Avant de publier un repo d'infra sur GitHub : checklist de sécurité

À faire **avant le premier `git push`**, car tout ce qui est poussé dans un repo public est copié et indexé, même
si on le supprime ensuite. Les robots scannent GitHub en continu à la recherche de clés.

| Vérification | Commande | Attendu sur OpsPilot |
|---|---|---|
| Fichiers suivis par Git | `git ls-files` | ni `*.tfstate`, ni `.terraform/`, ni `*.json` de clé, ni `.env` |
| Noms de fichiers sensibles dans **tout l'historique** | `git log --all --name-only --format="" \| sort -u \| grep -Ei "tfstate\|credentials\|\.pem\|\.key\|\.env\|secret"` | rien (`terraform.tfvars` est volontaire : il ne contient que l'ID du projet) |
| Secrets dans le **contenu** de chaque commit | `git grep -I -E "private_key\|refresh_token\|client_secret\|BEGIN .*PRIVATE\|AIza..." $(git rev-list --all)` | rien |
| Fichiers ignorés | `git status --ignored` | `.terraform/`, `.venv/`, `projet.md` (document privé) bien ignorés |

**Ce qui est public mais n'est pas un secret** : l'ID du projet (`opspilot-dev-518111`), le nom du bucket et l'e-mail
du deployer. Les connaître ne donne **aucun accès** : tout est protégé par l'IAM, sans clé existante. On évite
quand même d'y ajouter le **numéro de projet**, l'ID du **compte de facturation** ou des `uniqueId`, qui n'apportent rien
au lecteur.

**Les métadonnées des commits** : chaque commit contient le nom et l'**e-mail de l'auteur**, visibles publiquement.
GitHub propose une adresse **noreply** (`<id>+<login>@users.noreply.github.com`) pour ne pas exposer son e-mail
personnel. La changer pour les commits **déjà faits** oblige à réécrire l'historique, ce qui reste faisable tant que
rien n'est publié.

**Si un secret a été poussé** : le **révoquer immédiatement** (supprimer la clé côté GCP). Le retirer de l'historique
ne suffit pas, car il a pu être copié entre-temps.

### 🚀 Publication sur GitHub (2026-12-24)

Repo public : https://github.com/abdelhadi-essabri/opsPilot

**Le déroulé, dans l'ordre (une action, une validation)**

```
 github.com                      PC (Git)                                   GitHub
 ──────────                      ────────                                   ──────
 1. "Keep my email private"
    + "Block command line
      pushes that expose my email"
 2. repo PUBLIC et VIDE ───────► 3. ls-remote : le repo existe et est vide
                                 4. audit : e-mail perso hors métadonnées ?
                                 5. filter-branch : e-mail → noreply
                                 6. comparer l'arbre avant / après
                                 7. user.email local → noreply
                                 8. supprimer refs/original + revérifier
                                 9. audit complet (secrets + données perso)
                                10. remote add origin
                                11. push -u origin main ──────────────────► main publiée
                                12. ls-remote : hash distant = hash local ◄─┘
```

**Réécrire l'e-mail des commits (avant le premier push uniquement)**

```bash
git filter-branch --env-filter '
  if [ "$GIT_AUTHOR_EMAIL" = "ancien@mail" ]; then export GIT_AUTHOR_EMAIL="<id>+<login>@users.noreply.github.com"; fi
  if [ "$GIT_COMMITTER_EMAIL" = "ancien@mail" ]; then export GIT_COMMITTER_EMAIL="<id>+<login>@users.noreply.github.com"; fi
' -- --all
```

- Les **hashes de tous les commits changent**, parce qu'un hash couvre aussi l'auteur. Le **contenu** ne change pas :
  on le prouve en comparant `git rev-parse <ancien>^{tree}` et `git rev-parse main^{tree}`, qui doivent être
  identiques. Le hash d'**arbre** (*tree*) ne dépend que des fichiers.
- Git garde l'ancien historique dans `refs/original/`. C'est le filet de sécurité : on le supprime
  (`git update-ref -d refs/original/refs/heads/main`) une fois le résultat vérifié.
- Il ne faut **jamais** réécrire un historique déjà poussé et partagé : les clones des autres divergent. Ici, rien
  n'était publié.
- `git filter-repo` est l'outil recommandé aujourd'hui, mais il faut l'installer. `filter-branch` est intégré à Git
  et suffit pour quelques commits.
- **Penser au `user.email` local** (`git config --local user.email <noreply>`), sinon le **prochain** commit
  réintroduit l'ancien e-mail. GitHub refuserait alors le push, grâce à l'option « Block command line pushes ».

**Audit final : ce qui a été cherché dans tous les fichiers de tous les commits**

| Catégorie | Motif cherché (`git grep -iE ... $(git rev-list main)`) |
|---|---|
| Clés et certificats | `BEGIN .* PRIVATE KEY`, `"private_key"`, `"client_email"` (clé JSON de SA) |
| Jetons | `AIza…` (clé API Google), `ya29.` (jeton OAuth), `ghp_` / `github_pat_`, `AKIA…`, `sk-…` |
| Secrets en dur | `password\|secret\|token\|api_key = …` |
| Identifiants GCP sensibles | ID de facturation `XXXXXX-XXXXXX-XXXXXX`, numéro de projet ou d'organisation (10 à 13 chiffres) |
| Données personnelles | toutes les adresses e-mail, nom, chemins `C:\Users\<nom>`, IP, téléphone |
| Fichiers supprimés | `git log --name-only` : chemins présents dans l'historique mais plus dans `git ls-files` |

Résultat : rien de sensible. Les seuls faux positifs sont des hashes de `uv.lock` qui ressemblent à des numéros de téléphone.

⚠️ **Pièges**
- **`127.0.0.1 a refusé de se connecter`** au moment du login GitHub. Git Credential Manager ouvre le navigateur, puis
  GitHub renvoie vers un mini-serveur **local** (`127.0.0.1:<port>`). Sur un poste d'entreprise, un proxy ou une
  politique de sécurité peut bloquer cette redirection, et le push reste bloqué sur « please complete authentication ».
  **Solution : le *device code***, qui ne passe pas par localhost :
  `git -c credential.gitHubAuthModes=device push -u origin main`. On saisit le code affiché sur
  https://github.com/login/device. Le jeton est ensuite enregistré dans le Gestionnaire d'identification Windows.
- Une commande qui attend une saisie interactive (login, code) doit être lancée **par toi**, avec `!` dans Claude Code.
  Sinon, la fenêtre ou le code risque de ne pas s'afficher.
- Créer le repo GitHub **vide** (ni README, ni licence, ni `.gitignore`), sinon le premier push est refusé : les deux
  historiques n'ont pas d'ancêtre commun.

🎯 **À retenir**
- Avant de publier, on audite **tout l'historique**, pas seulement la dernière version : un secret supprimé dans un
  commit récent reste lisible dans les anciens.
- Un ID de projet, un nom de bucket ou l'e-mail d'un service account sont des **identifiants**, pas des identifiants
  de connexion. Sans permission IAM, ils ne donnent aucun accès.
- Le *device flow* OAuth sert à se connecter quand le navigateur ne peut pas joindre l'application (serveur sans
  écran, proxy, SSH). C'est aussi lui qu'utilisent `gh auth login` et `gcloud auth login --no-browser`.

---

## Journal des commandes : qui a fait quoi

Trace chronologique de **chaque action** du projet : qui l'a faite, où, pourquoi, et avec quel résultat.
Ce journal permet de **rejouer le projet de mémoire** et de distinguer ce que tu as fait toi-même de ce que Claude
a vérifié.

**Légende**
- **Qui** : 👤 **toi** (création ou modification de ressources, commandes interactives) ou 🤖 **Claude**
  (vérifications en lecture seule, documentation, commits Git locaux).
- **Où** : 🖥️ console GCP, 🌐 site github.com, ⌨️ PowerShell sur le PC, 💬 Claude Code (terminal Git Bash du PC), 📝 éditeur.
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
| 39 | 12-23 | 3c-bis | 🤖 | 💬 | ✏️ | `git commit` → `87909c8` (`artifact_registry.tf`, `outputs.tf`, carnet) | sauvegarder l'étape 3c | ✅ |
| 40 | 12-23 | 3d | 🤖 | 💬 | 👁️ | `gcloud iam service-accounts list` + `gcloud projects get-iam-policy` | état initial avant le deployer | aucun SA (pas de SA Compute par défaut, car l'API Compute est inactive) ; IAM projet : toi en `Owner` + service agent AR |
| 41 | 12-23 | 3d | 👤 | 🖥️ | ✏️ | IAM et administration → Comptes de service → Créer : `opspilot-deployer` (« OpsPilot deployer »), aucun rôle projet, aucun accès utilisateur | créer l'identité de la CI | ✅ |
| 42 | 12-23 | 3d | 👤 | 🖥️ | ✏️ | Artifact Registry → `opspilot-docker` puis `opspilot-python` → Autorisations → Ajouter un compte principal : deployer en **Rédacteur Artifact Registry** | donner le droit d'écrire, dépôt par dépôt | ✅ |
| 43 | 12-23 | 3d | 🤖 | 💬 | 👁️ | `gcloud iam service-accounts describe` / `keys list --managed-by=user` / `get-iam-policy` + `artifacts repositories get-iam-policy` (×2) + IAM projet filtré | vérifier les 3 pièces et l'absence de clé et de rôle projet | ✅ SA présent, 0 clé, politique du SA vide (`etag: ACAB`), `writer` sur les 2 dépôts, 0 rôle projet |
| 44 | 12-23 | 3d | 👤 | 🖥️ | ✏️ | Autorisations des 2 dépôts → suppression du deployer ; **puis** Comptes de service → `opspilot-deployer` → Supprimer | repartir de zéro avant Terraform, sans liaison orpheline | ✅ |
| 45 | 12-23 | 3d | 🤖 | 💬 | 👁️ | `gcloud iam service-accounts list` + `get-iam-policy` des 2 dépôts + IAM projet | vérifier la suppression | ✅ 0 SA, politiques des dépôts vides, aucune entrée `deleted:` |
| 46 | 12-23 | 3d-bis | 🤖 | 💬 | 👁️ | `terraform providers schema -json` (`google_service_account`, `..._repository_iam_member`) | arguments exacts du provider | ✅ attribut `member` calculé ; variantes `_iam_policy` / `_iam_binding` / `_iam_member` |
| 47 | 12-23 | 3d-bis | 👤 | 📝 | ✏️ | écriture de `iam.tf` (SA + 2 `_iam_member`) + output `deployer_service_account_email` | décrire le deployer en code | ✅ |
| 48 | 12-23 | 3d-bis | 👤 | ⌨️ | 👁️ | `terraform plan` | voir ce qui sera créé | ✅ `3 to add, 0 to change, 0 to destroy` ; e-mail du SA déjà connu dans le plan |
| 49 | 12-23 | 3d-bis | 🤖 | 💬 | 👁️ | `terraform fmt -check -diff` + `terraform validate` + relecture | relire le code | ✅ formaté, valide, conforme |
| 50 | 12-23 | 3d-bis | 👤 | ⌨️ | ✏️ | `terraform apply` → `yes` | créer le deployer et ses 2 liaisons par Terraform | ✅ `3 added` |
| 51 | 12-23 | 3d-bis | 🤖 | 💬 | 👁️ | `terraform state list` / `output` / `plan -detailed-exitcode -lock=false` + `gcloud iam service-accounts describe` / `keys list` + `get-iam-policy` des 2 dépôts + IAM projet | vérifier | ✅ 5 ressources dans le state, aucune dérive, 0 clé, `writer` sur les 2 dépôts, 0 rôle projet. **Nouveau `uniqueId`** (`1173…` contre `1152…` pour le SA créé à la main) : même nom, autre identité |
| 52 | 12-23 | 3d-bis | 🤖 | 💬 | ✏️ | `git commit` → `61300f3` (`iam.tf`, `outputs.tf`, carnet) | sauvegarder l'étape 3d | ✅ |
| 53 | 12-23 | GitHub | 🤖 | 💬 | 👁️ | `git remote -v` | savoir si le repo est relié à GitHub | aucun remote |
| 54 | 12-23 | GitHub | 👤 | — | — | **décision** : créer le repo GitHub maintenant (option 1) | nécessaire pour la WIF (3e) et la CI (4) | ✅ |
| 55 | 12-23 | GitHub | 🤖 | 💬 | 👁️ | `git ls-files`, noms sensibles dans `git log --all`, `git grep` de motifs de secrets sur **tous** les commits, `git status --ignored` | revue de sécurité avant publication | ✅ aucun secret, aucun state, aucune clé ; `projet.md` ignoré ; seule mention d'e-mail : l'exemple générique `toi@gmail.com` |
| 56 | 12-23 | GitHub | 🤖 | 💬 | 👁️ | `gh --version` | savoir si la CLI GitHub est disponible | non installée → création du repo par le site github.com |
| 57 | 12-23 | GitHub | 👤 | — | — | **décisions** : repo **public** (portfolio, CI gratuite) ; e-mail des commits remplacé par l'adresse **noreply** GitHub avant le premier push | ne pas exposer l'e-mail personnel | ✅ |
| 58 | 12-23 | pause | 🤖 | 💬 | 👁️ | `gcloud services list --enabled` + `gcloud storage du -s gs://...tfstate` + taille des dépôts AR | vérifier qu'aucune ressource ne coûte pendant la pause | ✅ aucune API de calcul (ni Compute, ni Cloud Run) ; bucket 11 Ko ; dépôts vides. Rien à désactiver |
| 59 | 12-23 | pause | 🤖 | 💬 | ✏️ | `git commit` du carnet (checklist de sécurité, journal 52-59) | sauvegarder avant la pause | ✅ (hash : voir `git log`) |
| 60 | 12-24 | GitHub | 🤖 | 💬 | 👁️ | `git log` / `git remote -v` / e-mails auteur et committer | revérifier l'état après la pause | ✅ 9 commits, aucun remote, Gmail sur les 9 commits |
| 61 | 12-24 | GitHub | 👤 | 🌐 github.com | ✏️ | Settings → Emails : « Keep my email private » + « Block command line pushes… » ; création du repo **public vide** `opsPilot` | préparer la publication | ✅ adresse noreply obtenue |
| 62 | 12-24 | GitHub | 🤖 | 💬 | 👁️ | `git ls-remote <url>` + `git grep` du Gmail dans les fichiers et les messages de tout l'historique | le repo existe-t-il et est-il vide ? le Gmail est-il ailleurs que dans les métadonnées ? | ✅ repo vide ; Gmail seulement dans les métadonnées |
| 63 | 12-24 | GitHub | 🤖 | 💬 | ✏️ | `git filter-branch --env-filter '…' -- --all` | remplacer le Gmail par l'adresse noreply sur les 9 commits | ✅ dernier commit `312eaba` → `049b351` ; arbre identique (`4a80bcc`) avant et après |
| 64 | 12-24 | GitHub | 🤖 | 💬 | ✏️ | `git config --local user.email <noreply>` | que les prochains commits n'exposent pas le Gmail | ✅ le global reste inchangé |
| 65 | 12-24 | GitHub | 🤖 | 💬 | ✏️ | `git update-ref -d refs/original/refs/heads/main` + revérification | supprimer la sauvegarde contenant l'ancien e-mail | ✅ seule `refs/heads/main` reste ; 0 Gmail |
| 66 | 12-24 | GitHub | 🤖 | 💬 | ✏️ | `git remote add origin https://github.com/abdelhadi-essabri/opsPilot.git` | relier le repo local à GitHub | ✅ |
| 67 | 12-24 | GitHub | 🤖 | 💬 | 👁️ | audit complet : clés, jetons, secrets, ID de facturation, numéros, e-mails, chemins, IP, téléphone, fichiers supprimés (demandé par toi) | rien de sensible dans le repo public | ✅ rien ; `terraform.tfvars` ne contient que l'ID du projet |
| 68 | 12-24 | GitHub | 🤖 | 💬 | ✏️ | `git push -u origin main` | publier | ❌ bloqué sur « please complete authentication » ; le navigateur affiche « 127.0.0.1 a refusé de se connecter » (redirection OAuth vers localhost bloquée). Push arrêté, rien envoyé |
| 69 | 12-24 | GitHub | 👤 | 💬 (`!`) | ✏️ | `git -c credential.gitHubAuthModes=device push -u origin main` + code saisi sur github.com/login/device | publier sans passer par localhost | ✅ `[new branch] main -> main` |
| 70 | 12-24 | GitHub | 🤖 | 💬 | 👁️ | `git ls-remote origin` + `git status -sb` | vérifier la publication | ✅ `origin/main` = `049b351` = `main` local |
| 71 | 12-24 | GitHub | 🤖 | 💬 | ✏️ | rédaction de la section « Publication sur GitHub » + journal 60-71 + `git commit` / `git push` | documenter | (voir `git log`) |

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
| **Principal** | Identité à qui on donne des droits : `user:`, `group:`, `serviceAccount:`, `principalSet:` (fédérée) |
| **Rôle IAM** | Paquet de permissions : de base (Owner/Editor/Viewer), prédéfini (par service) ou personnalisé |
| **Politique IAM** | Liste des liaisons « principal + rôle » attachée à une ressource ; héritée vers le bas |
| **Binding (liaison)** | Une entrée de politique IAM : un rôle accordé à un ou plusieurs principaux |
| **Authoritative** | Ressource IAM Terraform qui impose la liste complète (`_iam_policy`, `_iam_binding`) et supprime le reste |
| **Non-authoritative** | Ressource IAM Terraform qui ne gère que sa propre liaison (`_iam_member`) |
| **Dépendance implicite** | Ordre de création déduit par Terraform des références entre ressources |
| **`for_each`** | Boucle Terraform : une ressource par élément d'une liste ou d'une map |
| **AuthN / AuthZ** | Authentification (« qui es-tu ? », via un jeton) puis autorisation (« as-tu le droit ? », via la politique IAM) |
| **Workload** | Charge de travail (un service, un job, la CI) : on lui donne en général son propre SA |
| **Accès direct (WIF)** | Rôles donnés directement à une identité fédérée (`principalSet://...`), sans passer par un SA |
| **uniqueId** | Identifiant interne d'un SA : un SA recréé avec le même nom est une autre identité |
| **Clé de SA** | Fichier JSON = mot de passe permanent d'un service account. À ne jamais créer |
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
| Attribution de droits | IAM policy binding (projet ou ressource) | Role assignment (scope) | IAM policy attachée au rôle |
| Rôles larges à éviter | Owner / Editor | Owner / Contributor | AdministratorAccess / PowerUserAccess |
| Qui peut utiliser l'identité | rôles sur le SA (`workloadIdentityUser`…) | federated credential / RBAC sur l'identité | trust policy du rôle |
| Paquet de permissions | rôle (prédéfini / personnalisé) | role definition (built-in / custom) | policy (AWS managed / customer managed) |
| Fédération OIDC (CI sans clé) | Workload Identity Federation | Federated identity credential | IAM OIDC provider + `AssumeRoleWithWebIdentity` |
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

# --- Git / GitHub ---
git ls-remote <URL>                         # le repo distant existe ? quelles branches ? (vide = rien en retour)
git log --format='%ae | %ce' | sort | uniq -c   # e-mails auteur / committer de l'historique
git grep -inE "<motif>" $(git rev-list main)    # chercher dans TOUS les commits, pas seulement la version actuelle
git rev-parse <commit>^{tree}               # hash du contenu seul (identique = mêmes fichiers)
git config --local user.email <noreply>     # e-mail pour ce repo seulement
git remote add origin <URL>
git push -u origin main                     # premier push + suivi de origin/main
git -c credential.gitHubAuthModes=device push   # login GitHub par code si localhost est bloqué
```
