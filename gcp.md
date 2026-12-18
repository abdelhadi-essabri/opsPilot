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

*(Ce tableau sera complété à chaque nouveau service.)*

---

## Aide-mémoire des commandes

```bash
# --- Auth & config ---
gcloud auth login
gcloud auth application-default login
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
gcloud billing budgets list --billing-account=<ID>
```
