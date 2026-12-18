#!/bin/bash
set -e

DIR="/opt/argos-extended"

# Le script a besoin des droits root pour Docker, /opt/argos-extended et UFW
if [ "$(id -u)" -ne 0 ]; then
    echo "Lancez ce script avec sudo."
    exit 1
fi

# Confirmation rapide avant de supprimer
read -r -p "Supprimer Argos Extended ($DIR, conteneurs et règles UFW) ? [o/N] : " REP
if [ "$REP" != "o" ] && [ "$REP" != "O" ]; then
    echo "Annulé."
    exit 0
fi

# Arrêt et suppression du service systemd Argos
if [ -f /etc/systemd/system/argos.service ]; then
    echo "Suppression du service systemd Argos..."
    systemctl stop argos 2>/dev/null || true
    systemctl disable argos 2>/dev/null || true
    rm -f /etc/systemd/system/argos.service
    systemctl daemon-reload
fi
rm -f /etc/logrotate.d/argos-extended

# Arrêt et suppression des conteneurs, du réseau et des volumes Docker
if [ -f "$DIR/docker-compose.yml" ]; then
    echo "Suppression des conteneurs Docker..."
    cd "$DIR"
    docker compose down -v --remove-orphans
fi

# Suppression du dossier /opt/argos-extended (configs, certificats SSL, venv Argos)
if [ -d "$DIR" ]; then
    echo "Suppression du dossier $DIR..."
    rm -rf "$DIR"
fi

# Retrait des ports ouverts pour le projet (on garde bien le port 22 pour SSH)
echo "Nettoyage des règles UFW..."
ufw delete allow 80/tcp 2>/dev/null || true
ufw delete allow 443/tcp 2>/dev/null || true
ufw delete allow 10051/tcp 2>/dev/null || true

echo "Désinstallation d'Argos Extended terminée."
