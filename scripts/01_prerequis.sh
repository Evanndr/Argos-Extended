#!/bin/bash
set -e

# Mise à jour de la liste des paquets
echo "Mise à jour des paquets..."
apt-get update

# Installation des outils nécessaires pour la suite du déploiement
echo "Installation des outils de base..."
apt-get install -y ufw openssl curl python3-venv python3-pip

# Installation de Docker + Docker Compose (uniquement si pas déjà installé)
if ! command -v docker >/dev/null 2>&1; then
    echo "Installation de Docker..."
    curl -fsSL https://get.docker.com | sh
    systemctl enable --now docker
fi

# Règles par défaut : on bloque tout ce qui entre et on autorise ce qui sort
echo "Configuration du pare-feu UFW..."
ufw default deny incoming
ufw default allow outgoing

# Ouverture uniquement des ports utiles à Argos Extended
ufw allow 22/tcp      # SSH
ufw allow 80/tcp      # HTTP (redirigé vers HTTPS)
ufw allow 443/tcp     # HTTPS (Nginx pour Zabbix et GLPI)
ufw allow 10051/tcp   # Zabbix Server (agents)

# Activation du pare-feu et affichage de son état
ufw --force enable
ufw status
