#!/bin/bash
set -e

DIR="/opt/argos-extended"
CONFIGS="$(dirname "$0")/../configs"

# Petit raccourci pour lancer la console interne de GLPI dans son conteneur
glpi() {
    docker exec -u www-data noc-glpi php /var/www/glpi/bin/console "$@"
}

# Création des dossiers de travail dans /opt/argos-extended
echo "Préparation des dossiers dans $DIR..."
mkdir -p "$DIR/db-init" "$DIR/nginx/html" "$DIR/nginx/ssl" "$DIR/glpi"

# Vérifie que le fichier .env a bien été créé à partir de exemples/exemple.env
if [ ! -f "$DIR/.env" ] && [ ! -f "$CONFIGS/.env" ]; then
    echo "Erreur : crée d'abord configs/.env à partir de exemples/exemple.env."
    exit 1
fi

if [ ! -f "$DIR/docker-compose.yml" ]; then
    echo "Copie des fichiers de configuration..."
    cp "$CONFIGS/docker-compose.yml" "$DIR/"
    if [ ! -f "$DIR/.env" ]; then
        cp "$CONFIGS/.env" "$DIR/"
    fi
    cp "$CONFIGS/01-init-databases.sh" "$DIR/db-init/"
    chmod 755 "$DIR/db-init/01-init-databases.sh"
    cp "$CONFIGS/nginx.conf" "$DIR/nginx/"
    cp "$CONFIGS/index.html" "$DIR/nginx/html/"
    cp "$CONFIGS/apache-glpi.conf" "$DIR/glpi/"
    # Droits de lecture pour les conteneurs (Nginx, Apache, MariaDB) et protection de .env
    chmod 755 "$DIR" "$DIR/db-init" "$DIR/nginx" "$DIR/nginx/html" "$DIR/nginx/ssl" "$DIR/glpi"
    chmod 644 "$DIR/nginx/nginx.conf" "$DIR/nginx/html/index.html" "$DIR/glpi/apache-glpi.conf"
    chmod 600 "$DIR/.env"
fi

# Chargement des mots de passe (MYSQL_ROOT_PASSWORD, GLPI_DB_*, etc.) depuis .env
source "$DIR/.env"

# Démarrage de tous les conteneurs (MariaDB, Zabbix, GLPI, Nginx) en arrière-plan
echo "Démarrage des conteneurs Docker..."
cd "$DIR"
docker compose up -d

# MariaDB met quelques secondes à s'initialiser : on boucle tant qu'elle ne répond pas
echo "Attente du démarrage de MariaDB..."
until docker exec noc-mariadb mariadb-admin ping \
    -u root -p"$MYSQL_ROOT_PASSWORD" --silent; do
    sleep 2
done

# GLPI a besoin des fuseaux horaires dans MariaDB pour gérer les dates de tickets
echo "Chargement des fuseaux horaires dans MariaDB..."
docker exec noc-mariadb mariadb-tzinfo-to-sql /usr/share/zoneinfo \
    | docker exec -i noc-mariadb mariadb \
    -u root -p"$MYSQL_ROOT_PASSWORD" mysql

# Création automatique des tables GLPI (remplace l'assistant web de première installation)
echo "Installation de GLPI..."
glpi db:install \
    --db-host=mariadb \
    --db-name="$GLPI_DB_NAME" \
    --db-user="$GLPI_DB_USER" \
    --db-password="$GLPI_DB_PASS" \
    --default-language=fr_FR \
    --no-interaction --force

# Activation de l'utilisation des fuseaux horaires côté GLPI
glpi glpi:database:enable_timezones --no-interaction || true

# On récupère l'IP locale du serveur pour l'URL de base de GLPI
IP=$(hostname -I | awk '{print $1}')
IP=${IP:-127.0.0.1}

# On active l'API REST de GLPI directement en base (pour que Zabbix et Argos puissent créer des tickets)
echo "Activation de l'API REST GLPI..."
docker exec -i noc-mariadb mariadb -u root -p"$MYSQL_ROOT_PASSWORD" "$GLPI_DB_NAME" << SQL
UPDATE glpi_configs SET value = '1'
WHERE context = 'core'
  AND name IN ('enable_api', 'enable_api_login_credentials', 'enable_api_login_external_token');

UPDATE glpi_configs SET value = 'https://${IP}/glpi'
WHERE context = 'core' AND name = 'url_base';

UPDATE glpi_apiclients
SET ipv4_range_start = NULL, ipv4_range_end = NULL, ipv6 = NULL, is_active = 1
WHERE id = 1;
SQL

# On vide le cache GLPI pour appliquer la nouvelle configuration tout de suite
glpi cache:clear --no-interaction || true

echo "Conteneurs Argos Extended démarrés :"
docker compose ps
