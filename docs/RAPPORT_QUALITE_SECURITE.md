# Rapport qualité et sécurité — SonarQube et Trivy

Date de l'analyse : 5 décembre 2026 · Branche : `feat/sonarqube-trivy`

Ce rapport présente l'ajout de deux contrôles **DevSecOps** dans la pipeline CI, les failles
trouvées lors de la première analyse, les corrections appliquées et le résultat après correction.

| Outil | Rôle | Où dans la CI |
|---|---|---|
| **SonarQube** (Community) | Analyse statique du code : bugs, vulnérabilités, *security hotspots*, *code smells*, duplication, couverture des tests (JaCoCo) | Job `sonarqube`, en parallèle des tests |
| **Trivy** 0.77.0 | Failles connues (CVE) des **images Docker** (système + dépendances Java/Node) et erreurs de configuration des `Dockerfile` / `docker-compose.yml` | Job `docker`, juste après la construction des images, **avant** leur démarrage et leur publication |

---

## 1. Intégration dans la pipeline

```
push / pull request
   │
   ├── java (tests Maven 17/21) ──┐
   ├── frontend (build + Karma) ──┼──► docker : build ─► TRIVY images ─► TRIVY config ─► tests E2E ─► publication GHCR
   └── sonarqube ─────────────────┘                      (bloquant)      (bloquant)                  (main uniquement)
        tests + JaCoCo + analyse
        Quality Gate (bloquant)
```

**Règles de blocage**

| Contrôle | Le pipeline échoue si… |
|---|---|
| SonarQube | le *Quality Gate* d'un projet est en échec, ou un projet a au moins **une vulnérabilité** (`scripts/sonar-report.sh`) |
| Trivy images | une image contient une faille **CRITICAL ou HIGH qui a un correctif** (`--ignore-unfixed`) |
| Trivy config | un `Dockerfile` ou `docker-compose.yml` a une erreur de configuration **HIGH ou CRITICAL** |

Une image qui échoue n'est **ni démarrée, ni publiée** sur ghcr.io : une faille ne peut donc pas
arriver dans l'environnement de test par le workflow `release.yml`.

**Choix techniques**

- **SonarQube jetable** : le serveur tourne comme *service* du job GitHub Actions. Aucun compte
  SonarCloud ni secret à configurer ; le mot de passe admin et le jeton d'analyse sont générés
  aléatoirement à chaque exécution et masqués dans les logs (`::add-mask::`).
- **JaCoCo sans modifier les `pom.xml`** : les plugins sont appelés en ligne de commande avec une
  version fixée (`jacoco-maven-plugin:0.8.16`, `sonar-maven-plugin:5.9.0.7382`).
- **Trivy en image Docker à version fixée** (`aquasec/trivy:0.77.0`) plutôt qu'une action GitHub
  tierce : moins de dépendances externes dans la chaîne CI.
- **Rapports en artefacts** : `rapport-sonarqube` (tableau Markdown, aussi affiché dans le résumé
  du job) et `rapport-trivy` (un fichier par image + configuration).

---

## 2. Trivy — résultats avant et après correction

Analyse des 3 images construites par `docker compose build`, sévérités **HIGH** et **CRITICAL**.

| Image | Base | Avant | Après |
|---|---|---|---|
| `devops-backend` | Ubuntu 26.04 + JRE 17 | **4 CRITICAL, 10 HIGH** | **0** |
| `devops-users-microservice` | Ubuntu 26.04 + JRE 17 | 0 | 0 |
| `devops-frontend` | Alpine 3.24 + Nginx | **5 CRITICAL, 28 HIGH** | **0** |

### 2.1 Backend : dépendances Java vulnérables

| Paquet | Version | Failles | Version corrigée |
|---|---|---|---|
| `tomcat-embed-core` | 11.0.24 | 4 × **CRITICAL** (CVE-2026-65182, -65637, -65905, -68525) | 11.0.25 |
| `jackson-core` / `jackson-databind` (2.x et 3.x) | 2.21.5 / 3.1.5 | 10 × HIGH | 2.21.7 / 3.1.7 |

**Cause** : le backend utilisait Spring Boot **4.1.1**, alors que `users-microservice` (déjà en
4.1.2) n'avait aucune faille.
**Correction** : `backend/pom.xml` → Spring Boot **4.1.2**, qui embarque les versions corrigées de
Tomcat et Jackson. Les **18 tests** du backend passent après la montée de version.

### 2.2 Frontend : paquets Alpine et Nginx

| Origine | Failles | Exemples |
|---|---|---|
| Paquets Alpine non à jour | 1 CRITICAL, 26 HIGH | `brotli-libs`, `libxml2`, `libexpat`, `libssl3`, `curl`, `musl`, `zlib`, `busybox` |
| Nginx **1.30.6** (branche *stable*) | 4 CRITICAL, 2 HIGH | CVE-2026-113425, -121810, -123007, -123633 |

**Corrections** dans `frontend/Dockerfile` :
1. `apk upgrade --no-cache` au moment du build (en `root`), puis **retour à l'utilisateur
   non-root** `101` de l'image : le conteneur reste sans privilèges ;
2. image de base `nginxinc/nginx-unprivileged:mainline-alpine` (Nginx **1.31.7**) : la branche
   *mainline* reçoit les correctifs de sécurité de Nginx en premier ; la branche *stable* n'avait
   pas encore de version corrigée.

---

## 3. SonarQube — résultats

Analyse locale avec SonarQube Community 26.12 et le profil de règles par défaut (*Sonar way*).

| Projet | Tests | Quality Gate |
|---|---|---|
| `devops-backend` | 18 tests, 0 échec (couverture JaCoCo envoyée) | ✅ **PASSED** |
| `devops-users-microservice` | 7 tests, 0 échec (couverture JaCoCo envoyée) | ✅ **PASSED** |
| `devops-frontend` (Angular) | analysé par la CI (SonarScanner CLI) | voir l'artefact `rapport-sonarqube` |

À chaque exécution, la CI produit pour les 3 projets un tableau détaillé (Quality Gate, lignes,
bugs, vulnérabilités, *security hotspots*, *code smells*, couverture, duplication et notes A à E
de fiabilité, sécurité et maintenabilité). Il est affiché dans le résumé du job GitHub Actions
et téléchargeable dans l'artefact `rapport-sonarqube`.

---

## 4. Reproduire en local

```powershell
# Trivy : failles d'une image
docker compose build
docker run --rm -v //var/run/docker.sock:/var/run/docker.sock aquasec/trivy:0.77.0 image --severity HIGH,CRITICAL ghcr.io/tasnime-eljed/devops-backend:dev

# SonarQube : serveur local puis analyse du backend (jeton créé dans l'interface http://localhost:9000)
docker run -d --name sonarqube -p 9000:9000 sonarqube:community
cd backend
mvn org.jacoco:jacoco-maven-plugin:0.8.16:prepare-agent verify org.jacoco:jacoco-maven-plugin:0.8.16:report org.sonarsource.scanner.maven:sonar-maven-plugin:5.9.0.7382:sonar "-Dsonar.host.url=http://localhost:9000" "-Dsonar.token=<jeton>" "-Dsonar.projectKey=devops-backend"
```

---

## 5. Limites et pistes

- Le serveur SonarQube de la CI est **éphémère** : l'historique et la notion de « nouveau code »
  ne sont pas conservés d'une exécution à l'autre. Avec un serveur permanent (ou SonarCloud), le
  *Quality Gate* pourrait porter sur le nouveau code de chaque pull request.
- La couverture du frontend n'est pas encore envoyée à SonarQube (il faudrait activer le format
  `lcov` dans la configuration Karma).
- Les failles **sans correctif** (`--ignore-unfixed`) ne bloquent pas ; elles doivent être
  surveillées et corrigées dès qu'une version corrigée sort.
- Trivy pourrait aussi générer un **SBOM** (liste des composants, format CycloneDX) publié avec
  chaque version.
