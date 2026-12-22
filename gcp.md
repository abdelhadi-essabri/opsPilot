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
```
