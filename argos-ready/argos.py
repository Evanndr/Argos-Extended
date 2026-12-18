#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# Argos Extended : IDS réseau (Scapy) connecté à l'API REST de GLPI

from scapy.all import sniff, IP, ARP, get_if_addr, get_if_hwaddr, conf
from collections import Counter
import json
import logging
import queue
import signal
import sys
import time
from pathlib import Path
from datetime import datetime
from threading import Lock, Thread

import requests
import urllib3

# Désactive les alertes SSL liées au certificat auto-signé local de Nginx
urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

logging.basicConfig(
    format='%(asctime)s.%(msecs)03d [%(threadName)s] %(message)s',
    datefmt='%d/%m/%Y %H:%M:%S',
    level=logging.INFO,
)

# Chemin du fichier config.json (dans le même dossier que ce script)
DOSSIER_ARGOS = Path(__file__).parent
FICHIER_CONFIG = DOSSIER_ARGOS / "config.json"

# Mémoire anti-spam (cooldown) partagée entre tous les threads
HISTORIQUE_COOLDOWN = {}
VERROU_COOLDOWN = Lock()
CONFIG_CACHE = None


# --- Fonctions de liaison avec GLPI ---

def charger_config():
    """Lit les réglages GLPI depuis config.json (mis en cache après la 1re lecture)."""
    global CONFIG_CACHE
    if CONFIG_CACHE is None:
        with open(FICHIER_CONFIG, "r", encoding="utf-8") as f:
            CONFIG_CACHE = json.load(f)
    return CONFIG_CACHE


def verifier_cooldown(cle_alerte, duree_minutes=15):
    """Bloque les doublons pendant X minutes pour éviter de spammer GLPI."""
    maintenant = time.time()
    delai = duree_minutes * 60

    with VERROU_COOLDOWN:
        dernier = HISTORIQUE_COOLDOWN.get(cle_alerte)
        if dernier is not None and (maintenant - dernier) < delai:
            restant = int(delai - (maintenant - dernier))
            logging.info(f"[COOLDOWN] '{cle_alerte}' ignorée (encore {restant}s)")
            return False

        HISTORIQUE_COOLDOWN[cle_alerte] = maintenant
        return True


def creer_ticket_glpi(titre, description, urgence=4, cle_cooldown=None):
    """Ouvre un ticket d'incident dans GLPI via son API REST (urgence de 1 à 5)."""
    try:
        cfg = charger_config()
    except FileNotFoundError:
        logging.error(f"Config introuvable : {FICHIER_CONFIG}")
        return None

    cooldown = int(cfg.get("cooldown_minutes", 15))
    cle = cle_cooldown or titre
    if not verifier_cooldown(cle, cooldown):
        return None

    api_url = cfg["glpi_api_url"].rstrip("/")
    app_token = cfg["app_token"]
    user_token = cfg["user_token"]
    verify_ssl = bool(cfg.get("verify_ssl", False))
    session_token = None

    try:
        # 1. Ouverture de session sur l'API GLPI
        h_init = {
            "App-Token": app_token,
            "Authorization": f"user_token {user_token}",
        }
        r = requests.post(
            f"{api_url}/initSession",
            headers=h_init,
            verify=verify_ssl,
            timeout=10,
        )
        r.raise_for_status()
        session_token = r.json().get("session_token")
        if not session_token:
            logging.error("Impossible de récupérer session_token depuis GLPI.")
            return None

        # 2. Envoi du ticket d'incident (type 1 = Incident)
        h_sess = {
            "App-Token": app_token,
            "Session-Token": session_token,
        }
        payload = {
            "input": {
                "name": titre,
                "content": description,
                "urgency": urgence,
                "impact": urgence,
                "priority": urgence,
                "type": 1,
            }
        }
        r_ticket = requests.post(
            f"{api_url}/Ticket",
            headers=h_sess,
            json=payload,
            verify=verify_ssl,
            timeout=10,
        )
        r_ticket.raise_for_status()
        res = r_ticket.json()
        logging.info(f"[GLPI] Ticket créé (ID={res.get('id')}) : {titre}")
        return res

    except requests.RequestException as err:
        logging.error(f"[GLPI] Erreur lors de la création du ticket : {err}")
        return None

    finally:
        # 3. Fermeture propre de la session GLPI
        if session_token:
            try:
                requests.get(
                    f"{api_url}/killSession",
                    headers={
                        "App-Token": app_token,
                        "Session-Token": session_token,
                    },
                    verify=verify_ssl,
                    timeout=5,
                )
            except requests.RequestException:
                pass


# --- Workers de détection (un thread par type d'attaque) ---

class Paquets_trop_gros(Thread):
    def __init__(self, file_attente, taille_max):
        super().__init__(name="Thread-Taille", daemon=True)
        self.file_attente = file_attente
        self.taille_max = taille_max
        self.fichier_log = '/var/log/paquets_trop_gros.log'

    def run(self):
        while True:
            taille, ip_src = self.file_attente.get()  # Récupère ce qui a été mis dans la file d'attente
            if taille > self.taille_max:
                with open(self.fichier_log, 'a', encoding='utf-8') as f:  # Ouvre le fichier
                    f.write(f"{datetime.now().strftime('%d/%m/%Y %H:%M:%S.%f')[:-3]} paquet de {taille} octets en provenance de {ip_src}\n")  # Écrit dedans
                logging.warning(f"[TAILLE] {taille} octets de {ip_src}")
                creer_ticket_glpi(
                    titre=f"[ARGOS] Paquet anormalement gros depuis {ip_src}",
                    description=f"Paquet de {taille} octets en provenance de {ip_src}.",
                    urgence=3,
                    cle_cooldown=f"TAILLE:{ip_src}",
                )
            self.file_attente.task_done()  # task_done sert à dire "Supprime ce paquet de la Queue", sans ça le même paquet serait pris en boucle


class Trafic_repetitif(Thread):
    def __init__(self, file_attente, repetition_max):
        super().__init__(name="Thread-Flood", daemon=True)
        self.file_attente = file_attente
        self.repetition_max = repetition_max
        self.compteur = Counter()
        self.verrou = Lock()
        self.fichier_log = '/var/log/trafic_repetitif.log'

    def run(self):
        while True:
            ip_src, ip_dest, protocole = self.file_attente.get()  # Récupère ce qui a été mis dans la file d'attente
            flux = (ip_src, ip_dest, protocole)
            with self.verrou:
                self.compteur[flux] += 1
                nb = self.compteur[flux]
            if nb >= self.repetition_max:
                with open(self.fichier_log, 'a', encoding='utf-8') as f:  # Ouvre le fichier
                    f.write(f"{datetime.now().strftime('%d/%m/%Y %H:%M:%S.%f')[:-3]} {nb} paquets en provenance de {ip_src}\n")  # Écrit dedans
                logging.warning(f"[FLOOD] {nb} paquets de {ip_src}")
                creer_ticket_glpi(
                    titre=f"[ARGOS] Suspicion de flood depuis {ip_src}",
                    description=f"{nb} paquets en provenance de {ip_src} vers {ip_dest} (protocole {protocole}).",
                    urgence=4,
                    cle_cooldown=f"FLOOD:{ip_src}",
                )
            self.file_attente.task_done()  # task_done sert à dire "Supprime ce paquet de la Queue", sans ça le même paquet serait pris en boucle


class Scan_de_ports(Thread):
    def __init__(self, file_attente, seuil_scan):
        super().__init__(name="Thread-Scan", daemon=True)
        self.file_attente = file_attente
        self.seuil_scan = seuil_scan
        self.ports_scannes = {}
        self.verrou = Lock()
        self.fichier_log = '/var/log/scan_de_ports.log'

    def run(self):
        while True:
            ip_src, port_dest = self.file_attente.get()  # Récupère ce qui a été mis dans la file d'attente
            if port_dest:
                with self.verrou:
                    if ip_src not in self.ports_scannes:
                        self.ports_scannes[ip_src] = set()
                    self.ports_scannes[ip_src].add(port_dest)
                    nb_ports = len(self.ports_scannes[ip_src])
                if nb_ports >= self.seuil_scan:
                    with open(self.fichier_log, 'a', encoding='utf-8') as f:  # Ouvre le fichier
                        f.write(f"{datetime.now().strftime('%d/%m/%Y %H:%M:%S.%f')[:-3]} {nb_ports} ports scannés par {ip_src}\n")  # Écrit dedans
                    logging.warning(f"[SCAN] {ip_src} a touché {nb_ports} ports")
                    creer_ticket_glpi(
                        titre=f"[ARGOS] Scan de ports détecté depuis {ip_src}",
                        description=f"{nb_ports} ports différents scannés par {ip_src}.",
                        urgence=4,
                        cle_cooldown=f"SCAN:{ip_src}",
                    )
            self.file_attente.task_done()  # task_done sert à dire "Supprime ce paquet de la Queue", sans ça le même paquet serait pris en boucle


class Protocole_suspects(Thread):
    def __init__(self, file_attente):
        super().__init__(name="Thread-Proto", daemon=True)
        self.file_attente = file_attente
        self.dossier_actuel = Path(__file__).parent
        self.fichier_log = '/var/log/protocole_suspects.log'
        self.ports_ok = self.__charger_ports()

    def __charger_ports(self):
        chemin = self.dossier_actuel / 'ports_autorises.txt'
        ports = set()
        try:
            with open(chemin, 'r', encoding='utf-8') as f:  # Ouvre le fichier
                for ligne in f:
                    if ligne.strip().isdigit():
                        ports.add(int(ligne.strip()))  # Récupère les lignes
        except FileNotFoundError:
            pass
        return ports  # Retourne les ports

    def run(self):
        while True:
            ip_src, port_source, port_dest = self.file_attente.get()  # Récupère ce qui a été mis dans la file d'attente
            if port_dest is not None and port_source is not None:
                if int(port_source) > 10000:
                    if int(port_dest) not in self.ports_ok:
                        with open(self.fichier_log, 'a', encoding='utf-8') as f:
                            f.write(f"{datetime.now().strftime('%d/%m/%Y %H:%M:%S.%f')[:-3]} {ip_src} a envoyé un paquet sur le port {port_dest}\n")  # Écrit dedans
                        logging.warning(f"[PORT INTERDIT] {ip_src} vers {port_dest}")
                        creer_ticket_glpi(
                            titre=f"[ARGOS] Accès au port interdit {port_dest} par {ip_src}",
                            description=f"{ip_src} a envoyé un paquet sur le port interdit {port_dest}.",
                            urgence=3,
                            cle_cooldown=f"PORT:{ip_src}:{port_dest}",
                        )
            self.file_attente.task_done()  # task_done sert à dire "Supprime ce paquet de la Queue", sans ça le même paquet serait pris en boucle


class Arp_spoof(Thread):
    def __init__(self, file_attente, repetition_arp):
        super().__init__(name="Thread-ARP", daemon=True)
        self.file_attente = file_attente
        self.repetition_arp = repetition_arp
        self.compteur = Counter()
        self.verrou = Lock()
        self.fichier_log = '/var/log/arp_spoof.log'

    def run(self):
        while True:
            mac_source = self.file_attente.get()  # Récupère ce qui a été mis dans la file d'attente
            with self.verrou:
                self.compteur[mac_source] += 1  # Si le paquet a le même MAC source alors le compteur fait +1, sinon c'est un autre compteur
                nb = self.compteur[mac_source]
            if nb >= self.repetition_arp:
                with open(self.fichier_log, 'a', encoding='utf-8') as f:  # Ouvre le fichier
                    f.write(f"{datetime.now().strftime('%d/%m/%Y %H:%M:%S.%f')[:-3]} {nb} paquets en provenance de {mac_source}\n")  # Écrit dedans
                logging.warning(f"[ARP SPOOF] {nb} paquets ARP de {mac_source}")
                creer_ticket_glpi(
                    titre=f"[ARGOS] Suspicion ARP Spoofing ({mac_source})",
                    description=f"{nb} paquets ARP en provenance de {mac_source}.",
                    urgence=5,
                    cle_cooldown=f"ARP:{mac_source}",
                )
            self.file_attente.task_done()  # task_done sert à dire "Supprime ce paquet de la Queue", sans ça le même paquet serait pris en boucle


class Detection:
    def __init__(self, mon_ip):
        self.mon_ip = mon_ip
        self.fenetre_temps = 30
        self.dernier_reset = time.time()

        # Création des files d'attentes (Queues)
        self.q_taille_paquet = queue.Queue()
        self.q_flood = queue.Queue()
        self.q_scan = queue.Queue()
        self.q_proto = queue.Queue()
        self.q_arp = queue.Queue()

        # Création des workers
        self.worker_taille = Paquets_trop_gros(self.q_taille_paquet, 1500)
        self.worker_flood = Trafic_repetitif(self.q_flood, 100)
        self.worker_scan = Scan_de_ports(self.q_scan, 50)
        self.worker_proto = Protocole_suspects(self.q_proto)
        self.worker_arp = Arp_spoof(self.q_arp, 25)

        # Démarrage des Threads
        self.worker_taille.start()
        self.worker_flood.start()
        self.worker_scan.start()
        self.worker_proto.start()
        self.worker_arp.start()

    def analyser_paquet(self, paquet):
        self.__vider_compteurs()

        if paquet.haslayer(IP):  # Si c'est un Paquet IP
            ip_src = paquet[IP].src
            ip_dest = paquet[IP].dst
            protocole = paquet[IP].proto
            couche = paquet.getlayer('TCP') or paquet.getlayer('UDP')
            port_dest = couche.dport if couche else None
            port_src = couche.sport if couche else None
            taille_paquet = len(paquet)

            if ip_src == self.mon_ip:  # Si l'IP source est l'IP de notre machine on l'ignore (on analyse que ce qui rentre)
                pass
            elif ip_dest == self.mon_ip:
                est_suspect = False
                couche_tcp = paquet.getlayer('TCP')
                if couche_tcp is not None:       # Si c'est du TCP
                    if couche_tcp.flags == 'S':  # Si c'est du SYN
                        est_suspect = True       # Peut être suspect
                else:                            # C'est peut-être de l'UDP donc il faut le garder
                    est_suspect = True

                if est_suspect:                  # Si le paquet est suspect, on le met dans la file d'attente du Flood
                    self.q_flood.put((ip_src, ip_dest, protocole))  # On ajoute les informations du paquet dans les Queues
                self.q_taille_paquet.put((taille_paquet, ip_src))
                self.q_scan.put((ip_src, port_dest))
                self.q_proto.put((ip_src, port_src, port_dest))

        elif paquet.haslayer(ARP):
            mac_source = paquet[ARP].hwsrc
            self.q_arp.put(mac_source)

    def __vider_compteurs(self):
        heure_actuelle = time.time()
        if heure_actuelle - self.dernier_reset > self.fenetre_temps:
            with self.worker_flood.verrou:
                self.worker_flood.compteur.clear()
            with self.worker_scan.verrou:
                self.worker_scan.ports_scannes.clear()
            with self.worker_arp.verrou:
                self.worker_arp.compteur.clear()
            self.dernier_reset = heure_actuelle


def detecter_interface_active():
    # On regarde quelle interface porte la route par défaut (sortie réseau)
    iface, ip, _ = conf.route.route("0.0.0.0")
    if iface and ip and ip != "0.0.0.0":
        return iface
    else:
        return conf.iface #Sinon ca renvoie l'interface par défaut choisie par Scapy.


def main():
    # Mode --test-cooldown : vérifie le filtre anti-spam (sans démarrer l'écoute réseau)
    if "--test-cooldown" in sys.argv:
        cle = "ARP_FLOOD:192.168.1.99"
        print("1er déclenchement (attendu True)  :", verifier_cooldown(cle, 15))
        print("2e déclenchement  (attendu False) :", verifier_cooldown(cle, 15))
        return

    # Mode --test-glpi : crée un ticket réel dans GLPI puis vérifie que le doublon est bloqué
    if "--test-glpi" in sys.argv:
        r1 = creer_ticket_glpi(
            titre="[ARGOS TEST] Validation Argos Extended",
            description="Ticket de test envoyé automatiquement par argos.py.",
            urgence=4,
            cle_cooldown="TEST_ARGOS_EXTENDED",
        )
        assert r1 and r1.get("id"), "Échec création ticket GLPI depuis Argos"

        r2 = creer_ticket_glpi(
            titre="[ARGOS TEST] Doublon bloqué",
            description="Ne doit pas être créé.",
            urgence=4,
            cle_cooldown="TEST_ARGOS_EXTENDED",
        )
        assert r2 is None, "Le cooldown aurait dû bloquer le doublon"
        print(f"Test Argos -> GLPI + cooldown OK (Ticket ID={r1['id']}).")
        return




    # Sélection de l'interface réseau active
    interface_active = detecter_interface_active()
    conf.iface = interface_active

    mon_ip = get_if_addr(interface_active)
    ma_mac = get_if_hwaddr(interface_active)

    if ma_mac:
        print(f"[*] Interface utilisée : {interface_active}")
        print(f"[*] IP détectée : {mon_ip}")
    else:
        print(f"[!] ERREUR : Impossible de trouver {interface_active}.")
        sys.exit(1)

    # Lancement
    print(f"[*] Démarrage d'Argos Extended sur {mon_ip}...")
    detection = Detection(mon_ip)

    # Permet à systemctl stop d'arrêter proprement sniff() comme un Ctrl+C
    def arret_propre(signum, frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, arret_propre)

    try:
        sniff(iface=interface_active, prn=detection.analyser_paquet, store=0)

    finally:
        # sniff gère le Contrôle + C donc on utilise finally pour être sûr que ce code s'exécute
        print("\n[!] Arrêt en cours !")

        # On bloque le programme jusqu'à ce que chaque worker dise "task_done()" pour ne pas couper pendant l'écriture dans un fichier de logs
        detection.q_taille_paquet.join()
        detection.q_flood.join()
        detection.q_scan.join()
        detection.q_proto.join()
        detection.q_arp.join()

        print("[*] Argos est éteint avec succès. Au revoir !")


if __name__ == "__main__":
    main()
