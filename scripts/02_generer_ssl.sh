#!/bin/bash
set -e

SSL_DIR="/opt/argos-extended/nginx/ssl"

# On récupère l'IP locale de la VM (127.0.0.1 si aucune IP trouvée)
IP=$(hostname -I | awk '{print $1}')
IP=${IP:-127.0.0.1}

echo "Création du dossier $SSL_DIR..."
mkdir -p "$SSL_DIR"
chmod 755 /opt/argos-extended /opt/argos-extended/nginx "$SSL_DIR"

# Infos du certificat (valable 1 an pour argos.local, localhost et l'IP de la VM)
SUJET="/C=FR/O=Argos-Extended/CN=argos.local"
SAN="subjectAltName=DNS:argos.local,DNS:localhost,IP:127.0.0.1,IP:$IP"

echo "Génération de la clé privée et du certificat SSL..."
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
    -keyout "$SSL_DIR/noc.key" \
    -out "$SSL_DIR/noc.crt" \
    -subj "$SUJET" \
    -addext "$SAN"

# Seul root doit pouvoir lire la clé privée
echo "Réglage des permissions SSL..."
chmod 600 "$SSL_DIR/noc.key"
chmod 644 "$SSL_DIR/noc.crt"

# Vérification rapide du certificat créé
echo "Certificat généré :"
openssl x509 -in "$SSL_DIR/noc.crt" -noout -subject -dates
