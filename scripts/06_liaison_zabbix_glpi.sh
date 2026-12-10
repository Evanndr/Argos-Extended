#!/bin/bash
set -e

DIR="/opt/argos-extended"
source "$DIR/.env"
# Au vu de sa complexité, ce script a été re rédigé par une IA afin de le simplifier et de l'améliorer
#Ce qui est fait ici pourrait etre fait depuis les interfaces graphiques de GLPI et Zabbix

# --- 1. Génération des jetons API dans GLPI ---
# GLPI demande deux clés pour utiliser son API : un App-Token (pour l'appli) et un User-Token (pour l'utilisateur).
# On passe par le PHP interne de GLPI car GLPI chiffre les jetons en base avec sa propre clé (GLPIKey).
echo "Génération des jetons API dans GLPI..."
docker exec -i -u www-data noc-glpi php > "$DIR/glpi_api_tokens.txt" << 'PHP'
<?php
require "/var/www/glpi/inc/includes.php";
global $DB;
$key = new GLPIKey();

// On cherche si le client API "Argos-Extended" existe déjà
$res = $DB->request([
    "FROM"  => "glpi_apiclients",
    "WHERE" => ["name" => "Argos-Extended"],
    "LIMIT" => 1,
]);
$row = $res->current();

// S'il a déjà un App-Token valide on le garde, sinon on en crée un neuf
$app_token = "";
if ($row && !empty($row["app_token"])) {
    $app_token = @$key->decrypt($row["app_token"]);
}

if (empty($app_token)) {
    $app_token = bin2hex(random_bytes(20));
    $now = date("Y-m-d H:i:s");
    $data = [
        "name"             => "Argos-Extended",
        "is_active"        => 1,
        "ipv4_range_start" => null,
        "ipv4_range_end"   => null,
        "ipv6"             => null,
        "app_token"        => $key->encrypt($app_token),
        "app_token_date"   => $now,
        "date_mod"         => $now,
    ];
    if ($row) {
        $DB->update("glpi_apiclients", $data, ["id" => $row["id"]]);
    } else {
        $data["entities_id"] = 0;
        $data["is_recursive"] = 1;
        $data["dolog_method"] = 0;
        $data["date_creation"] = $now;
        $DB->insert("glpi_apiclients", $data);
    }
}

// Récupération (ou génération) du User-Token du compte admin "glpi"
$user = $DB->request([
    "FROM"  => "glpi_users",
    "WHERE" => ["name" => "glpi"],
    "LIMIT" => 1,
])->current();
$user_token = User::getToken((int)$user["id"], "api_token");

echo "GLPI_API_URL=https://127.0.0.1/glpi/apirest.php\n";
echo "GLPI_APP_TOKEN=$app_token\n";
echo "GLPI_USER_TOKEN=$user_token\n";
PHP

# On protège le fichier de jetons et on charge ses variables dans le script
chmod 600 "$DIR/glpi_api_tokens.txt"
source "$DIR/glpi_api_tokens.txt"
echo "Jetons enregistrés dans $DIR/glpi_api_tokens.txt"

# --- 2. Écriture de config.json pour Argos ---
# Argos lit ce fichier pour savoir à quelle URL et avec quels jetons ouvrir des tickets
echo "Mise à jour de config.json pour Argos..."
cat > "$DIR/argos/config.json" << EOF
{
  "glpi_api_url": "https://127.0.0.1/glpi/apirest.php",
  "app_token": "$GLPI_APP_TOKEN",
  "user_token": "$GLPI_USER_TOKEN",
  "cooldown_minutes": 15,
  "verify_ssl": false
}
EOF

# Seul root doit pouvoir lire config.json (il contient les jetons API)
chmod 600 "$DIR/argos/config.json"

# --- 3. Configuration automatique du webhook GLPI dans Zabbix ---
# Au lieu de cliquer dans 4 menus web de Zabbix, on fait les réglages via l'API Zabbix en Python
echo "Configuration du webhook GLPI dans Zabbix..."
SNMP_NETWORK="${SNMP_NETWORK:-192.168.1.0/24}"
SNMP_COMMUNITY="${SNMP_COMMUNITY:-public}"
"$DIR/argos/venv/bin/python3" - "$GLPI_APP_TOKEN" "$GLPI_USER_TOKEN" "$SNMP_NETWORK" "$SNMP_COMMUNITY" << 'PY'
import sys, time, urllib3, requests
urllib3.disable_warnings()

app_token, user_token, snmp_net, snmp_comm = sys.argv[1:5]
ZBX_URL = "https://127.0.0.1/zabbix/api_jsonrpc.php"

# Petite fonction pour envoyer une commande à l'API Zabbix
def zapi(method, params, token=None):
    headers = {"Content-Type": "application/json-rpc"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    body = {"jsonrpc": "2.0", "method": method, "params": params, "id": 1}
    r = requests.post(ZBX_URL, json=body, headers=headers, verify=False, timeout=15)
    data = r.json()
    if "error" in data:
        raise RuntimeError(f"Erreur Zabbix ({method}) : {data['error']}")
    return data["result"]

# Au 1er démarrage, Zabbix met quelques secondes à créer ses tables : on attend qu'il soit prêt
for _ in range(30):
    try:
        token = zapi("user.login", {"username": "Admin", "password": "zabbix"})
        break
    except Exception:
        time.sleep(3)
else:
    raise RuntimeError("Impossible de joindre l'API Zabbix après 90s.")

# A) Activation du connecteur "GLPI" intégré dans Zabbix avec nos jetons
mt = zapi("mediatype.get", {
    "filter": {"name": "GLPI"},
    "output": ["mediatypeid", "parameters"],
}, token)[0]
mt_id = mt["mediatypeid"]

reglages = {
    "glpi_url": "https://nginx/glpi",
    "glpi_legacy_api": "true",
    "glpi_app_token": app_token,
    "glpi_user_token": user_token,
    "zabbix_url": "https://127.0.0.1/zabbix",
    "tls_verify": "none",
}
params = []
for p in mt["parameters"]:
    val = reglages.get(p["name"], p["value"])
    params.append({"name": p["name"], "value": val})

zapi("mediatype.update", {
    "mediatypeid": mt_id,
    "status": 0,
    "parameters": params,
}, token)
print("Media Type GLPI activé.")

# B) Rattachement de ce connecteur GLPI au compte Admin
admin = zapi("user.get", {
    "filter": {"username": "Admin"},
    "output": ["userid"],
    "selectMedias": "extend",
}, token)[0]
admin_id = admin["userid"]

medias = [m for m in admin.get("medias", []) if m.get("mediatypeid") != mt_id]
medias.append({
    "mediatypeid": mt_id,
    "sendto": "glpi",
    "active": 0,
    "severity": 63,
    "period": "1-7,00:00-24:00",
})
zapi("user.update", {"userid": admin_id, "medias": medias}, token)
print("Média GLPI associé à Admin.")

# C) Règle automatique : dès qu'une alerte >= Warning arrive, Zabbix ouvre (puis ferme) un ticket GLPI
nom_action = "Auto-Ticketing GLPI (Argos Extended)"
existant = zapi("action.get", {
    "filter": {"name": nom_action},
    "output": ["actionid"],
}, token)

action = {
    "name": nom_action,
    "eventsource": 0,
    "status": 0,
    "esc_period": "1h",
    "filter": {
        "evaltype": 0,
        "conditions": [{"conditiontype": 4, "operator": 5, "value": "2"}],
    },
    "operations": [{
        "operationtype": 0,
        "esc_step_from": 1,
        "esc_step_to": 1,
        "opmessage_usr": [{"userid": admin_id}],
        "opmessage": {"default_msg": 1, "mediatypeid": mt_id},
    }],
    "recovery_operations": [{"operationtype": 11, "opmessage": {"default_msg": 1}}],
    "update_operations": [{"operationtype": 12, "opmessage": {"default_msg": 1}}],
}

if existant:
    action["actionid"] = existant[0]["actionid"]
    del action["eventsource"]
    zapi("action.update", action, token)
    print("Action auto-ticketing mise à jour.")
else:
    zapi("action.create", action, token)
    print("Action auto-ticketing créée.")

# D) On indique à Zabbix que son agent local tourne dans le conteneur "zabbix-agent"
hosts = zapi("host.get", {
    "filter": {"host": "Zabbix server"},
    "output": ["hostid"],
    "selectInterfaces": "extend",
}, token)
if hosts and hosts[0].get("interfaces"):
    iface_id = hosts[0]["interfaces"][0]["interfaceid"]
    zapi("hostinterface.update", {
        "interfaceid": iface_id,
        "useip": 0,
        "dns": "zabbix-agent",
        "ip": "127.0.0.1",
        "port": "10050",
    }, token)
    print("Hôte Zabbix server pointé vers zabbix-agent.")

# E) Configuration SNMP : macro {$SNMP_COMMUNITY}, groupe et découverte réseau auto (UDP 161)
macros = zapi("usermacro.get", {
    "globalmacro": True,
    "filter": {"macro": "{$SNMP_COMMUNITY}"},
    "output": ["globalmacroid"],
}, token)
if macros:
    zapi("usermacro.updateglobal", {
        "globalmacroid": macros[0]["globalmacroid"],
        "value": snmp_comm,
    }, token)
else:
    zapi("usermacro.createglobal", {
        "macro": "{$SNMP_COMMUNITY}",
        "value": snmp_comm,
    }, token)

# Groupe d'hôtes "Équipements SNMP"
grp_name = "Équipements SNMP"
grps = zapi("hostgroup.get", {"filter": {"name": grp_name}, "output": ["groupid"]}, token)
grp_id = grps[0]["groupid"] if grps else zapi("hostgroup.create", {"name": grp_name}, token)["groupids"][0]

# Règle de découverte réseau SNMPv2c sur la plage définie dans .env
drule_name = "Découverte SNMP (Argos Extended)"
drules = zapi("drule.get", {"filter": {"name": drule_name}, "output": ["druleid"]}, token)
drule_payload = {
    "name": drule_name,
    "iprange": snmp_net,
    "delay": "5m",
    "status": 0,
    "dchecks": [{
        "type": 11,  # 11 = SNMPv2 agent
        "ports": "161",
        "key_": "1.3.6.1.2.1.1.1.0",  # OID sysDescr
        "snmp_community": snmp_comm,
        "uniq": 0,
        "host_source": 1,
        "name_source": 0,
    }],
}
if drules:
    drule_id = drules[0]["druleid"]
    drule_payload["druleid"] = drule_id
    zapi("drule.update", drule_payload, token)
else:
    drule_id = zapi("drule.create", drule_payload, token)["druleids"][0]
print(f"Découverte SNMP configurée sur {snmp_net} (UDP 161).")

# Actions auto : associe "Linux by SNMP" (CPU > 90%) aux serveurs Linux et "Network Generic Device by SNMP" aux switches/routeurs
def creer_action_decouverte(nom, tpl_name, contient_linux):
    tpls = zapi("template.get", {"filter": {"name": tpl_name}, "output": ["templateid"]}, token)
    if not tpls:
        return
    tpl_id = tpls[0]["templateid"]
    conds = [
        {"conditiontype": 18, "operator": 0, "value": drule_id},         # Règle de découverte
        {"conditiontype": 10, "operator": 0, "value": "0"},              # Statut = Up
        {"conditiontype": 12, "operator": 2 if contient_linux else 3, "value": "Linux"},  # sysDescr contient / ne contient pas Linux
    ]
    payload = {
        "name": nom,
        "eventsource": 1,  # 1 = Discovery
        "status": 0,
        "filter": {"evaltype": 1, "conditions": conds},
        "operations": [
            {"operationtype": 2},  # Ajouter l'hôte
            {"operationtype": 4, "opgroup": [{"groupid": grp_id}]},
            {"operationtype": 6, "optemplate": [{"templateid": tpl_id}]},
        ],
    }
    ex = zapi("action.get", {"filter": {"name": nom}, "output": ["actionid"]}, token)
    if ex:
        payload["actionid"] = ex[0]["actionid"]
        del payload["eventsource"]
        zapi("action.update", payload, token)
    else:
        zapi("action.create", payload, token)

creer_action_decouverte("Auto-ajout Serveurs Linux (SNMP)", "Linux by SNMP", True)
creer_action_decouverte("Auto-ajout Switches / Réseau (SNMP)", "Network Generic Device by SNMP", False)
print("Actions d'auto-ajout SNMP (Switches + Serveurs Linux CPU > 90%) prêtes.")

# F) Template personnalisé GPU générique (NVIDIA / AMD) (> 90% -> ouvre ticket GLPI, < 85% -> ferme le ticket)
gpu_tpl_host = "GPU Argos Extended"
gpu_tpl_name = "GPU (Argos Extended)"
tgrp = zapi("templategroup.get", {"filter": {"name": "Templates/Operating systems"}, "output": ["groupid"]}, token)
if not tgrp:
    tgrp = zapi("templategroup.get", {"output": ["groupid"], "limit": 1}, token)
gpu_tpls = zapi("template.get", {"filter": {"host": gpu_tpl_host}, "output": ["templateid"]}, token)
if not gpu_tpls:
    gpu_tpl_id = zapi("template.create", {
        "host": gpu_tpl_host,
        "name": gpu_tpl_name,
        "groups": [{"groupid": tgrp[0]["groupid"]}],
    }, token)["templateids"][0]
    zapi("item.create", {
        "hostid": gpu_tpl_id,
        "name": "Utilisation GPU (%)",
        "key_": "gpu.utilization",
        "type": 0,        # Zabbix agent (UserParameter nvidia-smi / sysfs AMD)
        "value_type": 0,  # Numeric (float)
        "units": "%",
        "delay": "1m",
    }, token)
    zapi("trigger.create", {
        "description": "Utilisation GPU élevée (> 90%)",
        "expression": f"last(/{gpu_tpl_host}/gpu.utilization)>90",
        "recovery_mode": 1,
        "recovery_expression": f"last(/{gpu_tpl_host}/gpu.utilization)<85",
        "priority": 2,  # Warning -> ouvre & ferme automatiquement un ticket GLPI
    }, token)
    print("Template 'GPU (Argos Extended)' (> 90%) créé.")

zapi("user.logout", [], token)
PY

# --- 4. Tests rapides de la liaison ---
# On vérifie que le conteneur Zabbix arrive bien à joindre l'API GLPI en interne via Nginx
echo "Test réseau Zabbix -> GLPI..."
docker exec noc-zabbix-server curl -skf -X POST \
    -H "App-Token: $GLPI_APP_TOKEN" \
    -H "Authorization: user_token $GLPI_USER_TOKEN" \
    "https://nginx/glpi/apirest.php/initSession" > /dev/null
echo "Accès Zabbix -> GLPI OK."

# On teste Argos directement : création d'un ticket GLPI + blocage du doublon par le cooldown
echo "Test d'ouverture de ticket depuis Argos..."
"$DIR/argos/venv/bin/python3" "$DIR/argos/argos.py" --test-glpi

# Redémarrage du service Argos pour prendre en compte le nouveau config.json
systemctl restart argos 2>/dev/null || true

echo "Liaison Argos Extended (Zabbix <-> GLPI <-> Argos) terminée."
