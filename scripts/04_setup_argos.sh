#!/bin/bash
set -e

ARGOS="/opt/argos-extended/argos"
SRC="$(dirname "$0")/../argos-ready"

echo "Préparation du dossier $ARGOS..."
mkdir -p "$ARGOS"

# Copie des fichiers d'Argos dans /opt/argos-extended/argos
echo "Copie des fichiers d'Argos..."
cp "$SRC/argos.py" "$ARGOS/"
cp "$SRC/ports_autorises.txt" "$ARGOS/"
chmod +x "$ARGOS/argos.py"

# Création d'un venv Python isolé pour ne pas toucher aux paquets du système
echo "Création de l'environnement virtuel Python..."
python3 -m venv "$ARGOS/venv"

# Installation des bibliothèques Python une par une
echo "Installation des bibliothèques Python..."
"$ARGOS/venv/bin/pip" install requests   # Appels API vers GLPI et Zabbix
"$ARGOS/venv/bin/pip" install scapy      # Capture et analyse des paquets réseau


# Rotation automatique des logs d'Argos (conservation 6 mois, conforme RGPD)
cp "$(dirname "$0")/../configs/argos-logrotate" /etc/logrotate.d/argos-extended
chmod 644 /etc/logrotate.d/argos-extended

# Installation du service systemd (il sera démarré par le script 06 une fois config.json généré)
echo "Activation du service systemd argos..."
cp "$(dirname "$0")/../configs/argos.service" /etc/systemd/system/argos.service
systemctl daemon-reload
systemctl enable argos

echo "Argos Extended est installé et activé au démarrage (service argos)."
