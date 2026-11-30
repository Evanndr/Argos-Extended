#!/bin/bash
set -e

# Le script a besoin des droits root pour l'installation
if [ "$(id -u)" -ne 0 ]; then
    echo "Lancez ce script avec sudo."
    exit 1
fi

# On se place dans le dossier des scripts pour que ./01_... fonctionne toujours
cd "$(dirname "$0")"

./01_prerequis.sh
./02_generer_ssl.sh
./03_deploiement.sh
./04_setup_argos.sh
./06_liaison_zabbix_glpi.sh
./05_verifications.sh

echo "Installation d'Argos Extended terminée !"
