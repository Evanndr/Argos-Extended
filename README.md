<p align="center">
  <img src="assets/banner.png" alt="Argos Extended" width="100%">
</p>

# Argos Extended

> *Projet réalisé dans le cadre d'une SAE du BUT Réseaux & Télécommunications — Université de Rouen Normandie.*

**Argos Extended** est une plateforme complète de supervision réseau, de détection d'intrusion (IDS) et de gestion automatique d'incidents, pensée pour être déployée rapidement sur une machine Linux (Debian / Ubuntu) via Docker Compose et quelques scripts Bash simples.

Elle combine :
- **Argos (`argos.py`)** : sonde IDS maison en Python / Scapy qui analyse le trafic entrant en temps réel, journalise les anomalies et ouvre automatiquement des tickets d'incident dans GLPI (avec filtre anti-spam de 15 minutes).
- **Zabbix 7.0 LTS** : supervision système et réseau avec ouverture et clôture automatique de tickets dans GLPI via Webhook.
- **GLPI 10** : gestion de parc informatique et centre de tickets ITSM (API REST activée).
- **MariaDB 10.11** : base de données mutualisée et isolée pour Zabbix et GLPI.
- **Nginx (HTTPS)** : reverse proxy frontal avec certificat SSL auto-signé et redirection automatique HTTP → HTTPS.
- **UFW** : pare-feu configuré au strict minimum nécessaire.

---

## Comment ça marche ?

```text
                       ┌───────────────────────────────────────────────┐
  Navigateur / Admin ──▶  Nginx HTTPS (redirection du port 80 vers 443)│
                       │   ├── /         ──▶ Portail Argos Extended    │
                       │   ├── /zabbix/  ──▶ Zabbix Web                │
                       │   └── /glpi/    ──▶ GLPI Web + API REST       │
                       └───────────────────────┬───────────────────────┘
                                               │ (Réseau privé Docker)
                 ┌─────────────────────────────┴──────────────────────────────┐
                 ▼                                                            ▼
        ┌─────────────────┐         Webhook (alertes >= Warning)     ┌─────────────────┐
        │  Zabbix Server  │ ───────────────────────────────────────▶ │      GLPI       │
        │  (+ Agent)      │         ouverture / clôture auto         │   (Ticketing)   │
        └────────┬────────┘                                          └────────▲────────┘
                 │                                                            │
                 ▼                                                        API REST
        ┌─────────────────┐                                                   │
        │     MariaDB     │                                          ┌────────┴────────┐
        │ (zabbix + glpi) │                                          │   Sonde Argos   │
        └─────────────────┘                                          │ (Python/Scapy)  │
                                                                     └─────────────────┘
```

1. **Toute l'interface web passe en HTTPS** par Nginx sur le port `443`. Zabbix, GLPI et MariaDB ne sont pas exposés directement à l'extérieur.
2. **Côté supervision (Zabbix → GLPI)** : dès qu'un problème de gravité *Warning* ou supérieure apparaît dans Zabbix, un ticket est ouvert automatiquement dans GLPI, puis résolu automatiquement quand la situation revient à la normale.
3. **Côté sécurité réseau (Argos → GLPI)** : la sonde `argos.py` écoute automatiquement l'interface réseau active de la machine et répartit les paquets sur 5 threads d'analyse. Lorsqu'un seuil est dépassé, Argos écrit dans `/var/log/*.log` et crée un ticket dans GLPI. Un **cooldown de 15 minutes** par type d'alerte et source évite l'ouverture de doublons lors d'un flood.

---

## Structure du projet

```text
.
├── README.md
├── .gitignore                        # Empêche de pousser .env et les jetons sur GitHub
├── assets/                           # Logo et bannière (SVG + PNG HD)
├── argos-ready/
│   ├── argos.py                      # Sonde IDS Argos (Scapy + API REST GLPI)
│   └── ports_autorises.txt           # Liste blanche des ports autorisés sur la machine
├── configs/
│   ├── docker-compose.yml            # Stack Docker (MariaDB, Zabbix, GLPI, Nginx)
│   ├── 01-init-databases.sh          # Initialisation automatique des bases depuis .env
│   ├── nginx.conf                    # Configuration du reverse proxy HTTPS
│   ├── apache-glpi.conf              # Configuration Apache interne au conteneur GLPI
│   ├── index.html                    # Page d'accueil du portail Argos Extended
│   └── argos.service                 # Service systemd (lancement auto d'Argos au boot)
├── exemples/
│   ├── exemple.env                   # Modèle à copier en configs/.env avant installation
│   ├── config.exemple.json           # Exemple de configuration générée pour Argos
│   ├── ssl_cert_info.txt             # Exemple de sortie du certificat SSL
│   └── ufw_rules.txt                 # Exemple de règles pare-feu UFW
└── scripts/
    ├── Installation.sh               # Lance toute l'installation d'un coup (01 -> 06)
    ├── 01_prerequis.sh               # Paquets de base + pare-feu UFW
    ├── 02_generer_ssl.sh             # Certificat SSL auto-signé (OpenSSL)
    ├── 03_deploiement.sh             # Déploiement Docker + installation auto GLPI & API
    ├── 04_setup_argos.sh             # Création du venv Python + installation d'Argos
    ├── 05_verifications.sh           # Vérification UFW, Docker, Nginx, API et cooldown
    ├── 06_liaison_zabbix_glpi.sh     # Jetons GLPI, config Argos, webhook, découverte SNMP et GPU
    └── Deinstallation.sh             # Désinstallation propre d'Argos Extended
```

---

## Prérequis

- Une distribution Linux **64 bits** (`amd64` ou `arm64`) basée sur Debian (`apt` + `systemd`) : **Debian 12 / 13**, **Ubuntu 22.04 / 24.04** ou **Raspberry Pi OS 64-bit** *(Pi 4/5 avec 4 Go de RAM recommandés)*.
- Une connexion Internet (Docker, Docker Compose et les paquets sont installés automatiquement par `01_prerequis.sh`).
- **Git** et un compte disposant des droits **`sudo`**.
- Les ports suivants doivent être libres sur la machine : **`80/tcp`**, **`443/tcp`** et **`10051/tcp`** (Nginx et Zabbix Server).

---

## Téléchargement et installation

### 1. Cloner le dépôt

```bash
git clone https://github.com/Evanndr/Argos-Extended.git
cd Argos-Extended
```

### 2. Créer le fichier `.env`

Le fichier `configs/.env` n'est pas présent sur GitHub pour des raisons de sécurité. Il faut le créer à partir du modèle fourni :

```bash
cp exemples/exemple.env configs/.env
nano configs/.env
```

Renseigner les valeurs souhaitées (mots de passe MariaDB, Zabbix, GLPI et plage SNMP) :

```env
TZ=Europe/Paris

MYSQL_ROOT_PASSWORD=VotreMotDePasseRoot

ZABBIX_DB_NAME=zabbix
ZABBIX_DB_USER=zabbix
ZABBIX_DB_PASS=VotreMotDePasseZabbix

GLPI_DB_NAME=glpi
GLPI_DB_USER=glpi
GLPI_DB_PASS=VotreMotDePasseGlpi

SNMP_NETWORK=192.168.1.0/24
SNMP_COMMUNITY=public
```

> Les bases et utilisateurs MariaDB sont créés automatiquement avec **ces exactes valeurs** au premier lancement grâce à `configs/01-init-databases.sh`.

### 3. Lancer l'installation complète

```bash
chmod +x scripts/*.sh
cd scripts
sudo ./Installation.sh
```

> **Installation étape par étape** : il est aussi possible d'exécuter les scripts un par un dans l'ordre (`01` → `02` → `03` → `04` → `06` → `05`) pour suivre chaque phase séparément.

Tout le déploiement est installé proprement dans `/opt/argos-extended/`.

---

## Accès aux services

Remplacer `<IP_SERVEUR>` par l'adresse IP du serveur (ou `127.0.0.1` en local) :

| Service | URL | Identifiants par défaut |
| :--- | :--- | :--- |
| **Portail Argos Extended** | `https://<IP_SERVEUR>/` | — |
| **Zabbix 7.0** | `https://<IP_SERVEUR>/zabbix/` | `Admin` / `zabbix` |
| **GLPI 10** | `https://<IP_SERVEUR>/glpi/` | `glpi` / `glpi` |
| **API REST GLPI** | `https://<IP_SERVEUR>/glpi/apirest.php` | Jetons dans `/opt/argos-extended/glpi_api_tokens.txt` |

> Le certificat SSL étant auto-signé, le navigateur affichera un avertissement de sécurité lors de la première connexion : il suffit d'accepter le risque pour accéder au portail. Il est également recommandé de modifier les mots de passe par défaut après l'installation.

---

## Utilisation au quotidien

### 1. Consulter et traiter les tickets (GLPI)

1. Ouvrir **`https://<IP_SERVEUR>/glpi/`** et se connecter (`glpi` / `glpi`).
2. Aller dans le menu **Assistance → Tickets**.
3. Les incidents remontés automatiquement apparaissent dans la liste :
   - Les alertes réseau de la sonde IDS commencent par **`[ARGOS]`** (avec l'IP/MAC source, le type d'attaque et le niveau d'urgence).
   - Les alertes d'infrastructure remontées par **Zabbix** s'ouvrent automatiquement dès le niveau *Warning* et passent en statut **Résolu** dès que le problème disparaît.
4. Cliquer sur un ticket pour consulter les détails, ajouter un suivi, l'assigner à un technicien ou le clôturer.

### 2. Suivre la supervision et ajouter des machines (Zabbix)

1. Ouvrir **`https://<IP_SERVEUR>/zabbix/`** et se connecter (`Admin` / `zabbix`).
2. **Voir les alertes en cours** : menu **Surveillance → Problèmes**.
3. **Voir les métriques (CPU, RAM, réseau)** : menu **Surveillance → Hôtes** puis cliquer sur **Graphiques** (l'hôte local `Zabbix server` est déjà supervisé dès l'installation).
4. **Découverte automatique SNMP (switches, routeurs et serveurs)** :
   - Zabbix scanne automatiquement la plage `SNMP_NETWORK` (`UDP 161`, communauté `SNMP_COMMUNITY`) toutes les 5 minutes.
   - Tout **switch / routeur** détecté reçoit le template *Network Generic Device by SNMP* : s'il s'éteint ou ne répond plus, un ticket GLPI s'ouvre automatiquement puis se **clôture tout seul** dès son retour en ligne.
   - Tout **serveur Linux** détecté reçoit *Linux by SNMP* : dès que son **CPU dépasse 90 %**, un ticket GLPI s'ouvre automatiquement puis se **clôture tout seul** dès que la charge redescend.
   - Pour activer SNMP sur un serveur Linux distant :
     ```bash
     sudo apt install snmpd
     # Dans /etc/snmp/snmpd.conf : écouter sur 0.0.0.0:161 et autoriser rocommunity <SNMP_COMMUNITY>
     sudo systemctl restart snmpd
     ```
5. **Supervision GPU (> 90 % — NVIDIA / AMD)** :
   - Le template générique **`GPU (Argos Extended)`** est pré-créé dans Zabbix (alerte *Warning* dès `> 90 %`, clôture auto sous `< 85 %`).
   - Sur le serveur à superviser, installer `zabbix-agent` (pointant vers `<IP_SERVEUR>:10051`), ajouter dans `/etc/zabbix/zabbix_agentd.conf` la ligne correspondant à la carte graphique, redémarrer l'agent et associer le template à l'hôte dans Zabbix :
     ```ini
     # Pour un GPU NVIDIA :
     UserParameter=gpu.utilization,nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits

     # Pour un GPU AMD (Linux) :
     UserParameter=gpu.utilization,cat /sys/class/drm/card0/device/gpu_busy_percent
     ```

### 3. Suivre les alertes d'Argos en temps réel

La sonde Argos tourne en continu en arrière-plan :
- Flux en direct : `sudo journalctl -u argos -f`
- Historique complet par type d'attaque : fichiers `/var/log/paquets_trop_gros.log`, `/var/log/trafic_repetitif.log`, `/var/log/scan_de_ports.log`, `/var/log/protocole_suspects.log` et `/var/log/arp_spoof.log`.

---

## Utilisation de la sonde IDS Argos

### Exécution automatique en arrière-plan (service systemd)

L'ensemble du projet démarre **automatiquement au démarrage du serveur**, sans avoir besoin de laisser un terminal ouvert :
- Les conteneurs Docker redémarrent automatiquement (`restart: unless-stopped`).
- La sonde **Argos** tourne en arrière-plan via le service systemd **`argos.service`** (détection automatique de l'interface réseau active).

Commandes utiles pour piloter Argos :

```bash
sudo systemctl status argos       # Vérifier que la sonde tourne
sudo journalctl -u argos -f       # Suivre les alertes en temps réel
sudo systemctl restart argos      # Redémarrer (ex. après modification de ports_autorises.txt)
sudo systemctl stop argos         # Arrêter la sonde
```

### Détections actives

| Détecteur | Seuil par défaut | Fichier de log | Urgence GLPI |
| :--- | :--- | :--- | :---: |
| **Paquets trop gros** | Taille > 1500 octets | `/var/log/paquets_trop_gros.log` | 3 (Moyenne) |
| **Flood / trafic répétitif** | ≥ 100 paquets SYN ou UDP en 30 s | `/var/log/trafic_repetitif.log` | 4 (Haute) |
| **Scan de ports** | ≥ 50 ports distincts touchés en 30 s | `/var/log/scan_de_ports.log` | 4 (Haute) |
| **Port interdit** | Port destination absent de `ports_autorises.txt` | `/var/log/protocole_suspects.log` | 3 (Moyenne) |
| **ARP Spoofing** | ≥ 25 paquets ARP d'une même MAC en 30 s | `/var/log/arp_spoof.log` | 5 (Critique) |

Les ports autorisés peuvent être ajustés dans `/opt/argos-extended/argos/ports_autorises.txt` (un numéro de port par ligne).

### Tester rapidement Argos

- **Tester le filtre anti-spam (cooldown)** sans démarrer l'écoute réseau :
  ```bash
  /opt/argos-extended/argos/venv/bin/python3 /opt/argos-extended/argos/argos.py --test-cooldown
  ```
- **Tester la création d'un ticket GLPI** + blocage immédiat du doublon :
  ```bash
  sudo /opt/argos-extended/argos/venv/bin/python3 /opt/argos-extended/argos/argos.py --test-glpi
  ```

---

## Sécurité

- **Pare-feu UFW** : tout trafic entrant est bloqué par défaut, sauf :
  - `22/tcp` (SSH)
  - `80/tcp` (uniquement redirigé en `301` vers HTTPS)
  - `443/tcp` (Nginx HTTPS)
  - `10051/tcp` (Zabbix Server pour les agents distants)
- **Gestion des secrets** : `.env`, `glpi_api_tokens.txt` et `config.json` sont exclus du dépôt via `.gitignore`, et protégés en `chmod 600` (lecture réservée à `root`) dans `/opt/argos-extended/`.

---

## Désinstallation

Pour supprimer proprement **Argos Extended** (conteneurs, volumes Docker, `/opt/argos-extended` et règles UFW 80/443/10051) **sans toucher à SSH (`22/tcp`), aux autres conteneurs Docker ni à ce dépôt** :

```bash
sudo ./scripts/Deinstallation.sh
```

---

## Difficultés rencontrées et solutions

| Problème rencontré | Cause | Solution mise en place |
| :--- | :--- | :--- |
| **Jetons API GLPI rejetés** | GLPI 10 chiffre ses jetons en base de données (`GLPIKey`) : un jeton inséré en clair en SQL ne fonctionne pas. | Génération via les classes PHP natives de GLPI (`GLPIKey` et `User::getToken()`) dans `06_liaison_zabbix_glpi.sh`. |
| **API REST GLPI inaccessible derrière Nginx** | Apache dans le conteneur GLPI ne servait pas l'application sous `/glpi` et masquait l'en-tête HTTP `Authorization`. | Ajout d'un `Alias /glpi` et d'une règle `RewriteRule` transmettant `HTTP_AUTHORIZATION` dans `configs/apache-glpi.conf`. |
| **Flood de tickets dans GLPI** | Lors d'une attaque répétitive (ex. flood SYN ou ARP), chaque paquet au-dessus du seuil déclenchait un nouveau ticket. | Mise en place d'un cooldown par couple `(type, source)` protégé par un verrou (`Lock`) entre les threads d'Argos. |
| **Erreurs `403` (Nginx) et `502` (GLPI) à l'installation** | Selon l'`umask` du système hôte, les fichiers montés en volume n'étaient pas lisibles par les utilisateurs internes des conteneurs. | Application explicite des droits (`chmod 755`/`644` sur les configs, `600` sur les secrets) dans `02` et `03`. |
| **Erreur API Zabbix au premier démarrage** | Sur une base vierge, `zabbix-server` met quelques dizaines de secondes à importer son schéma SQL avant que l'API réponde. | Ajout d'une boucle d'attente dans `06_liaison_zabbix_glpi.sh` avant de configurer le webhook GLPI. |

---

## Point de vigilance

La partie IDS est développée par un étudiant et fonctionne en mode IDS hôte (HIDS), avec encore quelques faux positifs.
Ce projet n'a pas pour objectif d'être utilisé sur un réseau sensible mais plutôt dans un réseau domestique ou un laboratoire de test.

> **Pour les faux positifs sur les paquets > 1500 octets** : sous Linux, la carte réseau peut regrouper plusieurs paquets TCP avant la capture (GRO/LRO). Pour éviter ces faux positifs, il est possible de désactiver cette option sur l'interface écoutée :
> ```bash
> sudo ethtool -K <interface> gro off lro off
> ```

---

## Origine du projet & Remerciements

Le Système de Détection d’Intrusion (IDS) **Argos** trouve son origine dans un projet de **BTS CIEL** réalisé au **Lycée Paul Cornu** à **Lisieux**. La partie détection réseau, développée par l’auteur lors de ce projet initial, a été reprise et étendue ici pour donner naissance à **Argos Extended** (infrastructure NOC complète avec Docker, Zabbix, GLPI et Nginx HTTPS) dans le cadre d’une SAE du **BUT Réseaux & Télécommunications — Université de Rouen Normandie**, supervisée par **Monsieur Thomas Lecoq**.

Remerciements à **Monsieur Nicolas Deslandes**, professeur de BTS CIEL au Lycée Paul Cornu à Lisieux, pour avoir proposé le sujet initial, ainsi qu’aux trois camarades ayant collaboré sur les autres volets du projet Argos d’origine.

---


## Licence

Ce projet est distribué sous licence **Apache 2.0** — voir le fichier [`LICENSE`](LICENSE) pour plus de détails.
Toute réutilisation ou redistribution doit conserver la mention de l'auteur d'origine et indiquer clairement les modifications apportées aux fichiers.
