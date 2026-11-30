#!/bin/bash
set -e

DIR="/opt/argos-extended"

echo "Pare-feu UFW"
ufw status

echo "Conteneurs Docker"
cd "$DIR"
docker compose ps

echo "Tests Web via Nginx"

# HTTP doit renvoyer 301 (redirection vers HTTPS)
echo -n "HTTP (redirection) : "
CODE=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1/ || true)
[ "$CODE" = "301" ] && echo "OK" || echo "ERREUR (code $CODE)"

# HTTPS doit renvoyer 200
echo -n "Portail Argos Extended : "
CODE=$(curl -skL -o /dev/null -w "%{http_code}" https://127.0.0.1/ || true)
[ "$CODE" = "200" ] && echo "OK" || echo "ERREUR (code $CODE)"

echo -n "Zabbix : "
CODE=$(curl -skL -o /dev/null -w "%{http_code}" https://127.0.0.1/zabbix/ || true)
[ "$CODE" = "200" ] && echo "OK" || echo "ERREUR (code $CODE)"

echo -n "GLPI : "
CODE=$(curl -skL -o /dev/null -w "%{http_code}" https://127.0.0.1/glpi/ || true)
[ "$CODE" = "200" ] && echo "OK" || echo "ERREUR (code $CODE)"

# API GLPI doit renvoyer 200 (authentification valide)
echo -n "API GLPI : "
CODE=$(curl -sk -u glpi:glpi -o /dev/null -w "%{http_code}" \
    https://127.0.0.1/glpi/apirest.php/initSession || true)
[ "$CODE" = "200" ] && echo "OK" || echo "ERREUR (code $CODE)"

echo -n "Service Argos (systemd) : "
systemctl is-active --quiet argos && echo "OK" || echo "ERREUR (inactif)"

echo "Test du module Argos (cooldown)"
"$DIR/argos/venv/bin/python3" "$DIR/argos/argos.py" --test-cooldown

echo "Vérification Argos Extended terminée."
