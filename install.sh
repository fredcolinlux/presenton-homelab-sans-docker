#!/usr/bin/env bash
# Installeur complet de Presenton (version homelab, sans Docker) pour Debian 13.
#
# Le code source de Presenton v0.9.13-beta, deja modifie (liens et options vers
# le cloud retires, import PPTX, galerie locale, API Playground ajoutes), est
# fourni dans vendor/presenton. L'installation ne clone donc rien.
#
# Usage (en root) :
#   ./install.sh                 menu
#   ./install.sh install         installer (pose des questions si terminal)
#   ./install.sh install --yes   installer sans question (valeurs par defaut / options)
#   ./install.sh update          mettre a jour le code depuis ce depot (garde donnees et config)
#   ./install.sh configure       rechanger les adresses (Ollama, ComfyUI, URL publique)
#   ./install.sh check           verifier l'installation et les connexions
#   ./install.sh backup          sauvegarder donnees + config
#   ./install.sh uninstall       desinstaller (garde les donnees, sauf --purge)
#
# Options d'installation / configuration :
#   --ollama-url URL        ex. http://IP_OLLAMA:11434  (ou http://127.0.0.1:11434)
#   --ollama-model NOM      defaut : qwen3.5:9b
#   --comfy-primary IP      PC Windows principal (RTX 5070 Ti), port 8188
#   --comfy-backup IP       PC Windows de secours (RTX 3070 Ti), port 8188
#   --no-images             desactiver la generation d'images
#   --public-url URL        ex. http://IP_PRESENTON:5001
#   --port PORT             port nginx de Presenton (defaut 5001)
#   --export-core-archive FICHIER   archive export-core fournie localement
#   --allow-export-download autoriser UN telechargement de export-core (voir NOTICE-HOMELAB.md)
#   --no-start              ne pas demarrer les services a la fin
#   --yes                   ne poser aucune question
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="${SCRIPT_DIR}/vendor/presenton"
PRESENTON_VERSION="v0.9.13-beta"
EXPORT_CORE_VERSION="1.1.2"
EXPORT_CORE_NAME="presenton-export-core-opensource-${EXPORT_CORE_VERSION}.tgz"

PRESENTON_ROOT="${PRESENTON_ROOT:-/opt/presenton}"
PRESENTON_DATA="${PRESENTON_DATA:-/var/lib/presenton}"
PRESENTON_CACHE="${PRESENTON_CACHE:-/var/cache/presenton}"
ENV_DIR="${PRESENTON_ENV_DIR:-/etc/presenton}"
ENV_FILE="${ENV_DIR}/presenton.env"
ANSWERS_FILE="${ENV_DIR}/installer.conf"
BACKUP_DIR="${PRESENTON_BACKUP_DIR:-/var/backups/presenton}"
PRESENTON_USER="presenton"
NODE_MAJOR_REQUIRED=22
NPM_PIN="11.16.0"
SPACY_MODEL_URL="https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.8.0/en_core_web_sm-3.8.0-py3-none-any.whl"

ASSUME_YES=0
NO_START=0
OPT_OLLAMA_URL=""
OPT_OLLAMA_MODEL=""
OPT_COMFY_PRIMARY=""
OPT_COMFY_BACKUP=""
OPT_NO_IMAGES=0
OPT_PUBLIC_URL=""
OPT_PORT=""
OPT_EXPORT_ARCHIVE="${EXPORT_CORE_ARCHIVE:-}"
ALLOW_EXPORT_DOWNLOAD=0
PURGE=0

if [[ -t 1 ]]; then
  C_BLUE=$'\e[1;34m'; C_GREEN=$'\e[1;32m'; C_YELLOW=$'\e[1;33m'; C_RED=$'\e[1;31m'; C_OFF=$'\e[0m'
else
  C_BLUE=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_OFF=""
fi
say()  { echo "${C_BLUE}==>${C_OFF} $*"; }
ok()   { echo "${C_GREEN}  [OK]${C_OFF} $*"; }
warn() { echo "${C_YELLOW}  [!]${C_OFF} $*" >&2; }
die()  { echo "${C_RED}ERREUR :${C_OFF} $*" >&2; exit 1; }

usage() { sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

need_root() {
  [[ "${EUID}" -eq 0 ]] || die "à lancer en root (connecte-toi en root, par exemple avec « su - », puis : ./install.sh $*)"
}

# Lance une commande sous l'utilisateur presenton (outil disponible meme quand aucun outil d'elevation n'est installe, cas de nombreux
# conteneurs LXC). runuser vient du paquet util-linux, installé par défaut sur Debian.
run_as_presenton() {
  local ru workdir="/tmp"
  [[ -d "${PRESENTON_ROOT}" ]] && workdir="${PRESENTON_ROOT}"
  ru="$(command -v runuser || true)"
  [[ -z "${ru}" && -x /usr/sbin/runuser ]] && ru=/usr/sbin/runuser
  if [[ -n "${ru}" ]]; then
    ( cd "${workdir}" && "${ru}" -u "${PRESENTON_USER}" -- "$@" )
  else
    local cmd="" a
    for a in "$@"; do cmd+="$(printf '%q' "${a}") "; done
    ( cd "${workdir}" && su -s /bin/bash - "${PRESENTON_USER}" -c "${cmd}" )
  fi
}

have_systemd() {
  command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]
}

svc() {
  if have_systemd; then
    systemctl "$@"
  else
    warn "systemd absent : commande ignorée : systemctl $*"
  fi
}

# ---------------------------------------------------------------- questions
interactive() { [[ "${ASSUME_YES}" -eq 0 && -t 0 ]]; }

ask() {
  # ask "Question" "defaut" -> reponse dans REPLY_ASK
  local prompt="$1" default="$2" answer=""
  if interactive; then
    read -r -p "${prompt} [${default}] : " answer || true
  fi
  REPLY_ASK="${answer:-$default}"
}

ask_yes_no() {
  local prompt="$1" default="$2" answer=""
  if interactive; then
    read -r -p "${prompt} (o/n) [${default}] : " answer || true
  fi
  answer="${answer:-$default}"
  [[ "${answer}" =~ ^[oOyY] ]]
}

load_answers() {
  OLLAMA_URL_CFG="http://127.0.0.1:11434"
  OLLAMA_MODEL_CFG="qwen3.5:9b"
  COMFY_PRIMARY_CFG=""
  COMFY_BACKUP_CFG=""
  IMAGES_CFG="comfyui"
  PUBLIC_URL_CFG=""
  PORT_CFG="5001"
  if [[ -f "${ANSWERS_FILE}" ]]; then
    # shellcheck disable=SC1090
    . "${ANSWERS_FILE}"
  fi
}

save_answers() {
  mkdir -p "${ENV_DIR}"
  cat > "${ANSWERS_FILE}" <<EOF
# Réponses de l'installeur (./install.sh configure pour les changer)
OLLAMA_URL_CFG="${OLLAMA_URL_CFG}"
OLLAMA_MODEL_CFG="${OLLAMA_MODEL_CFG}"
COMFY_PRIMARY_CFG="${COMFY_PRIMARY_CFG}"
COMFY_BACKUP_CFG="${COMFY_BACKUP_CFG}"
IMAGES_CFG="${IMAGES_CFG}"
PUBLIC_URL_CFG="${PUBLIC_URL_CFG}"
PORT_CFG="${PORT_CFG}"
EOF
  chmod 0640 "${ANSWERS_FILE}"
}

detect_ip() {
  hostname -I 2>/dev/null | awk '{print $1}'
}

clean_url() {
  local u="$1"
  u="${u%/}"
  echo "${u}"
}

collect_answers() {
  load_answers
  if [[ -z "${PUBLIC_URL_CFG}" ]]; then
    local ip; ip="$(detect_ip)"
    PUBLIC_URL_CFG="http://${ip:-127.0.0.1}:${PORT_CFG}"
  fi

  if interactive; then
    echo
    echo "Configuration réseau. Appuie sur Entrée pour garder la valeur entre crochets."
  fi
  [[ -n "${OPT_OLLAMA_URL}" ]] && OLLAMA_URL_CFG="${OPT_OLLAMA_URL}"
  ask "Adresse d'Ollama (sans / à la fin)" "${OLLAMA_URL_CFG}"; OLLAMA_URL_CFG="$(clean_url "${REPLY_ASK}")"
  [[ -n "${OPT_OLLAMA_MODEL}" ]] && OLLAMA_MODEL_CFG="${OPT_OLLAMA_MODEL}"
  ask "Modèle texte Ollama" "${OLLAMA_MODEL_CFG}"; OLLAMA_MODEL_CFG="${REPLY_ASK}"

  if [[ "${OPT_NO_IMAGES}" -eq 1 ]]; then
    IMAGES_CFG="none"
  else
    [[ -n "${OPT_COMFY_PRIMARY}" ]] && { COMFY_PRIMARY_CFG="${OPT_COMFY_PRIMARY}"; IMAGES_CFG="comfyui"; }
    [[ -n "${OPT_COMFY_BACKUP}" ]] && COMFY_BACKUP_CFG="${OPT_COMFY_BACKUP}"
    if interactive; then
      local def="o"; [[ "${IMAGES_CFG}" == "none" ]] && def="n"
      if ask_yes_no "Générer les images avec ComfyUI sur un PC Windows du réseau ?" "${def}"; then
        IMAGES_CFG="comfyui"
        ask "IP du PC ComfyUI principal (RTX 5070 Ti), vide = plus tard" "${COMFY_PRIMARY_CFG:-aucune}"; COMFY_PRIMARY_CFG="${REPLY_ASK}"
        [[ "${COMFY_PRIMARY_CFG}" == "aucune" ]] && COMFY_PRIMARY_CFG=""
        if [[ -n "${COMFY_PRIMARY_CFG}" ]]; then
          ask "IP du PC ComfyUI de secours (RTX 3070 Ti), vide = aucun" "${COMFY_BACKUP_CFG:-aucun}"; COMFY_BACKUP_CFG="${REPLY_ASK}"
          [[ "${COMFY_BACKUP_CFG}" == "aucun" ]] && COMFY_BACKUP_CFG=""
        fi
      else
        IMAGES_CFG="none"
      fi
    fi
  fi

  [[ -n "${OPT_PORT}" ]] && PORT_CFG="${OPT_PORT}"
  [[ "${PORT_CFG}" =~ ^[0-9]+$ ]] || die "port invalide : ${PORT_CFG}"
  [[ -n "${OPT_PUBLIC_URL}" ]] && PUBLIC_URL_CFG="${OPT_PUBLIC_URL}"
  if [[ -z "${OPT_PUBLIC_URL}" ]] && interactive; then
    ask "Adresse où tu ouvriras Presenton dans le navigateur" "${PUBLIC_URL_CFG}"
    PUBLIC_URL_CFG="${REPLY_ASK}"
  fi
  PUBLIC_URL_CFG="$(clean_url "${PUBLIC_URL_CFG}")"

  local ip
  for ip in "${COMFY_PRIMARY_CFG}" "${COMFY_BACKUP_CFG}"; do
    [[ -z "${ip}" ]] && continue
    [[ "${ip}" =~ ^[A-Za-z0-9._-]+(:[0-9]+)?$ ]] || die "adresse ComfyUI invalide : ${ip}"
  done
  [[ "${OLLAMA_URL_CFG}" =~ ^https?://[^[:space:]]+$ ]] || die "adresse Ollama invalide : ${OLLAMA_URL_CFG} (exemple : http://IP_OLLAMA:11434)"

  echo
  echo "Résumé :"
  echo "  Ollama          : ${OLLAMA_URL_CFG} (modèle ${OLLAMA_MODEL_CFG})"
  if [[ "${IMAGES_CFG}" == "none" ]]; then
    echo "  Images          : désactivées"
  else
    echo "  ComfyUI principal: ${COMFY_PRIMARY_CFG:-non renseigné (à faire plus tard : ./install.sh configure)}"
    echo "  ComfyUI secours : ${COMFY_BACKUP_CFG:-aucun}"
  fi
  echo "  Adresse web     : ${PUBLIC_URL_CFG} (port ${PORT_CFG})"
  if interactive; then
    ask_yes_no "Continuer ?" "o" || die "annulé."
  fi
}

# ------------------------------------------------------------ configuration
set_env_var() {
  # set_env_var FICHIER NOM VALEUR : remplace la ligne active ou l'ajoute
  local file="$1" key="$2" value="$3"
  if grep -qE "^${key}=" "${file}"; then
    python3 - "${file}" "${key}" "${value}" <<'PY'
import sys
path, key, value = sys.argv[1:4]
lines = open(path, encoding="utf-8").read().splitlines()
done = False
out = []
for line in lines:
    if line.startswith(key + "=") and not done:
        out.append(f"{key}={value}")
        done = True
    else:
        out.append(line)
open(path, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
  else
    echo "${key}=${value}" >> "${file}"
  fi
}

unset_env_var() {
  local file="$1" key="$2"
  sed -i -E "/^${key}=/d" "${file}"
}

write_config() {
  mkdir -p "${ENV_DIR}"
  if [[ ! -f "${ENV_FILE}" ]]; then
    cp "${SCRIPT_DIR}/presenton.env.example" "${ENV_FILE}"
    ok "créé ${ENV_FILE}"
  else
    cp -a "${ENV_FILE}" "${ENV_FILE}.bak-$(date +%Y%m%d-%H%M%S)"
    ok "${ENV_FILE} existe déjà : réglages réseau mis à jour, le reste est conservé"
  fi
  set_env_var "${ENV_FILE}" LLM ollama
  set_env_var "${ENV_FILE}" OLLAMA_URL "${OLLAMA_URL_CFG}"
  set_env_var "${ENV_FILE}" OLLAMA_MODEL "${OLLAMA_MODEL_CFG}"
  set_env_var "${ENV_FILE}" MEM0_LLM_BASE_URL "${OLLAMA_URL_CFG}"
  set_env_var "${ENV_FILE}" MEM0_LLM_MODEL "${OLLAMA_MODEL_CFG}"
  set_env_var "${ENV_FILE}" START_OLLAMA false
  set_env_var "${ENV_FILE}" PRESENTON_PUBLIC_URL "${PUBLIC_URL_CFG}"
  set_env_var "${ENV_FILE}" PRESENTON_COMMUNITY_ENABLED false
  set_env_var "${ENV_FILE}" DISABLE_ANONYMOUS_TRACKING true
  if [[ "${IMAGES_CFG}" == "none" ]]; then
    set_env_var "${ENV_FILE}" DISABLE_IMAGE_GENERATION true
  else
    set_env_var "${ENV_FILE}" IMAGE_PROVIDER comfyui
    set_env_var "${ENV_FILE}" COMFYUI_URL http://127.0.0.1:8188
    unset_env_var "${ENV_FILE}" DISABLE_IMAGE_GENERATION
  fi
  chown root:"${PRESENTON_USER}" "${ENV_FILE}"
  chmod 0640 "${ENV_FILE}"

  if [[ ! -f "${ENV_DIR}/comfyui-workflow.json" ]]; then
    install -m 0644 "${SCRIPT_DIR}/comfyui/sdxl-turbo-api-workflow.json" "${ENV_DIR}/comfyui-workflow.json"
  fi
  chown root:"${PRESENTON_USER}" "${ENV_DIR}/comfyui-workflow.json"
  chmod 0640 "${ENV_DIR}/comfyui-workflow.json"
  save_answers
}

with_port() {
  local hostport="$1"
  [[ "${hostport}" == *:* ]] && echo "${hostport}" || echo "${hostport}:8188"
}

write_comfy_proxy() {
  local target=/etc/nginx/sites-available/comfyui-presenton
  if [[ "${IMAGES_CFG}" == "none" || -z "${COMFY_PRIMARY_CFG}" ]]; then
    rm -f /etc/nginx/sites-enabled/comfyui-presenton
    if [[ "${IMAGES_CFG}" != "none" ]]; then
      warn "aucune IP ComfyUI : le proxy local 127.0.0.1:8188 n'est pas activé."
    fi
    return 0
  fi
  {
    echo "# Généré par install.sh — ne pas modifier à la main (./install.sh configure)"
    echo "# Presenton -> 127.0.0.1:8188 -> PC principal ; le PC de secours ne sert que si le principal est éteint."
    echo "# Pas de répartition de charge : Presenton relit /history et /view sur le PC qui a généré l'image."
    echo "upstream comfyui_presenton {"
    echo "  server $(with_port "${COMFY_PRIMARY_CFG}") max_fails=2 fail_timeout=15s;"
    [[ -n "${COMFY_BACKUP_CFG}" ]] && echo "  server $(with_port "${COMFY_BACKUP_CFG}") backup;"
    echo "}"
    cat <<'EOF'

server {
  listen 127.0.0.1:8188;
  listen [::1]:8188;
  server_name _;
  client_max_body_size 100M;
  location / {
    proxy_pass http://comfyui_presenton;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_connect_timeout 10s;
    proxy_send_timeout 3100s;
    proxy_read_timeout 3100s;
  }
}
EOF
  } > "${target}"
  ln -sfn "${target}" /etc/nginx/sites-enabled/comfyui-presenton
  ok "proxy ComfyUI local : 127.0.0.1:8188 -> ${COMFY_PRIMARY_CFG}${COMFY_BACKUP_CFG:+ (secours ${COMFY_BACKUP_CFG})}"
}

write_nginx_site() {
  install -m 0644 "${SCRIPT_DIR}/nginx/presenton-maps.conf" /etc/nginx/conf.d/presenton-maps.conf
  sed -E "s/^([[:space:]]*listen \[::\]:)5001;/\1${PORT_CFG};/; s/^([[:space:]]*listen )5001;/\1${PORT_CFG};/" \
    "${SCRIPT_DIR}/nginx/presenton.conf" > /etc/nginx/sites-available/presenton
  ln -sfn /etc/nginx/sites-available/presenton /etc/nginx/sites-enabled/presenton
  write_comfy_proxy
  if nginx -t 2>&1 | sed 's/^/    /'; then
    if have_systemd && systemctl is-active --quiet nginx; then
      systemctl reload nginx
    elif ! have_systemd && pgrep -x nginx >/dev/null 2>&1; then
      nginx -s reload || true
    else
      svc enable nginx >/dev/null 2>&1 || true
      svc start nginx || warn "nginx n'a pas démarré (normal si systemd est absent)."
    fi
  else
    die "nginx -t a échoué. Un autre site utilise-t-il déjà le port ${PORT_CFG} ?"
  fi
}

# ----------------------------------------------------------------- paquets
install_packages() {
  say "Paquets système Debian"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends \
    ca-certificates curl git gnupg build-essential python3 \
    nginx fontconfig imagemagick zstd \
    fonts-liberation \
    fonts-noto-core fonts-noto-extra fonts-noto-mono \
    fonts-noto-ui-core fonts-noto-ui-extra \
    fonts-noto-cjk fonts-noto-cjk-extra fonts-noto-color-emoji \
    tesseract-ocr tesseract-ocr-eng tesseract-ocr-fra \
    chromium chromium-common \
    xdg-utils

  local need_node=1
  if command -v node >/dev/null 2>&1; then
    local major; major="$(node -p 'process.versions.node.split(".")[0]')"
    if [[ "${major}" -ge "${NODE_MAJOR_REQUIRED}" ]]; then
      ok "Node $(node -v) déjà présent."
      need_node=0
    fi
  fi
  if [[ "${need_node}" -eq 1 ]]; then
    say "Node.js ${NODE_MAJOR_REQUIRED} (NodeSource ; Debian 13 fournit Node 20, trop ancien)"
    curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
    apt-get install -y -qq --no-install-recommends nodejs
  fi
  command -v npm >/dev/null 2>&1 || die "npm introuvable après l'installation de Node."
  local npm_major; npm_major="$(npm -v | cut -d. -f1)"
  if [[ "${npm_major}" -lt 11 ]]; then
    npm install --global --silent "npm@${NPM_PIN}"
  fi
  ok "npm $(npm -v)"

  if ! command -v uv >/dev/null 2>&1 && [[ ! -x /root/.local/bin/uv ]]; then
    say "uv (installe Python 3.11 ; Debian 13 fournit Python 3.13)"
    curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin sh
  fi
  if ! command -v uv >/dev/null 2>&1 && [[ -x /root/.local/bin/uv ]]; then
    ln -sf /root/.local/bin/uv /usr/local/bin/uv
  fi
  command -v uv >/dev/null 2>&1 || die "uv introuvable."
  ok "uv $(uv --version | awk '{print $2}')"
}

create_user_and_dirs() {
  if ! id "${PRESENTON_USER}" >/dev/null 2>&1; then
    useradd --system --create-home --home-dir "${PRESENTON_DATA}" \
      --shell /usr/sbin/nologin "${PRESENTON_USER}"
  fi
  mkdir -p \
    "${PRESENTON_ROOT}" \
    "${PRESENTON_DATA}/app_data/"{exports,images,uploads,fonts,templates,pptx-to-html,pptx-to-json,mem0} \
    "${PRESENTON_DATA}/tmp" \
    "${PRESENTON_CACHE}/"{huggingface,fastembed,fastembed-icons} \
    "${ENV_DIR}" /opt/presenton-scripts
  fix_data_permissions
}

fix_data_permissions() {
  # Sur Debian 13, useradd crée le home en 0700 (HOME_MODE 0700 dans /etc/login.defs),
  # ce qui bloque nginx (www-data) en 403 sur /app_data/templates, /images, /exports, etc.
  chmod 0755 "${PRESENTON_DATA}" "${PRESENTON_DATA}/app_data"
  local d
  for d in exports images uploads fonts templates pptx-to-html pptx-to-json; do
    [[ -d "${PRESENTON_DATA}/app_data/${d}" ]] && chmod 0755 "${PRESENTON_DATA}/app_data/${d}"
  done
}

copy_source() {
  [[ -f "${VENDOR_DIR}/servers/fastapi/server.py" ]] || die "vendor/presenton introuvable. Décompresse ou clone le dépôt complet."
  say "Copie du code Presenton ${PRESENTON_VERSION} (déjà modifié) vers ${PRESENTON_ROOT}"
  # Remplace le code, garde les dépendances déjà installées et les caches.
  local item
  for item in "${PRESENTON_ROOT:?}"/* "${PRESENTON_ROOT}"/.[!.]*; do
    [[ -e "${item}" ]] || continue
    case "$(basename "${item}")" in
      node_modules|presentation-export|document-extraction-liteparse|.cache) ;;
      *) rm -rf "${item}" ;;
    esac
  done
  cp -a "${VENDOR_DIR}/." "${PRESENTON_ROOT}/"
  echo "${PRESENTON_VERSION}+homelab" > "${PRESENTON_ROOT}/.homelab-version"
  chown -R "${PRESENTON_USER}:${PRESENTON_USER}" "${PRESENTON_ROOT}" "${PRESENTON_DATA}" "${PRESENTON_CACHE}"
}

find_export_archive() {
  EXPORT_ARCHIVE=""
  if [[ -n "${OPT_EXPORT_ARCHIVE}" ]]; then
    [[ -f "${OPT_EXPORT_ARCHIVE}" ]] || die "archive introuvable : ${OPT_EXPORT_ARCHIVE}"
    EXPORT_ARCHIVE="${OPT_EXPORT_ARCHIVE}"
  elif [[ -f "${SCRIPT_DIR}/vendor/export-core/${EXPORT_CORE_NAME}" ]]; then
    EXPORT_ARCHIVE="${SCRIPT_DIR}/vendor/export-core/${EXPORT_CORE_NAME}"
  elif [[ -f "${SCRIPT_DIR}/${EXPORT_CORE_NAME}" ]]; then
    EXPORT_ARCHIVE="${SCRIPT_DIR}/${EXPORT_CORE_NAME}"
  fi
}

require_export_source() {
  find_export_archive
  if [[ -n "${EXPORT_ARCHIVE}" || "${ALLOW_EXPORT_DOWNLOAD}" -eq 1 || -f "${PRESENTON_ROOT}/presentation-export/presenton-export-version.json" ]]; then
    return 0
  fi
  if interactive && ask_yes_no "Autoriser le téléchargement unique du module d'export export-core ?" "n"; then
    ALLOW_EXPORT_DOWNLOAD=1
    return 0
  fi
  cat >&2 <<EOF
${C_RED}ERREUR :${C_OFF} le module d'export @presenton/export-core ${EXPORT_CORE_VERSION} n'est pas fourni.
  Ce dépôt ne l'embarque pas, car il n'indique aucune licence de redistribution.
  Deux solutions :
    1. Récupère le fichier ${EXPORT_CORE_NAME}
       et relance avec :  ./install.sh install --export-core-archive /chemin/${EXPORT_CORE_NAME}
       (ou copie-le dans vendor/export-core/ du dépôt)
    2. Ou autorise son téléchargement unique pendant l'installation :
       ./install.sh install --allow-export-download
EOF
  exit 1
}

build_app() {
  find_export_archive
  local export_env=""
  if [[ -n "${EXPORT_ARCHIVE}" ]]; then
    local cached_archive="${PRESENTON_CACHE}/presentation-export/${EXPORT_CORE_NAME}"
    install -d -m 0755 -o "${PRESENTON_USER}" -g "${PRESENTON_USER}" "${PRESENTON_CACHE}/presentation-export"
    if [[ "$(readlink -f "${EXPORT_ARCHIVE}")" != "$(readlink -f "${cached_archive}" 2>/dev/null || true)" ]]; then
      install -m 0644 -o "${PRESENTON_USER}" -g "${PRESENTON_USER}" "${EXPORT_ARCHIVE}" "${cached_archive}"
    fi
    export_env="export EXPORT_CORE_ARCHIVE='${cached_archive}';"
    ok "export-core : archive locale ${EXPORT_ARCHIVE}"
  elif [[ "${ALLOW_EXPORT_DOWNLOAD}" -eq 1 ]]; then
    export_env="export HOMELAB_ALLOW_EXPORT_DOWNLOAD=1;"
    warn "export-core : téléchargement unique autorisé (--allow-export-download)."
  elif [[ -f "${PRESENTON_ROOT}/presentation-export/presenton-export-version.json" ]]; then
    ok "export-core : déjà installé dans ${PRESENTON_ROOT}/presentation-export"
  else
    cat >&2 <<EOF
${C_RED}ERREUR :${C_OFF} le module d'export @presenton/export-core ${EXPORT_CORE_VERSION} n'est pas fourni.
  Ce dépôt ne l'embarque pas, car il n'indique aucune licence de redistribution.
  Deux solutions :
    1. Récupère le fichier ${EXPORT_CORE_NAME}
       et relance avec :  ./install.sh install --export-core-archive /chemin/${EXPORT_CORE_NAME}
       (ou copie-le dans vendor/export-core/ du dépôt)
    2. Ou autorise son téléchargement unique pendant l'installation :
       ./install.sh install --allow-export-download
EOF
    exit 1
  fi

  say "Backend Python 3.11"
  run_as_presenton bash -c "
    set -euo pipefail
    cd '${PRESENTON_ROOT}/servers/fastapi'
    uv python install 3.11
    uv sync --frozen --no-dev
    uv pip install '${SPACY_MODEL_URL}'
    export HF_HOME='${PRESENTON_CACHE}/huggingface'
    export FASTEMBED_CACHE_PATH='${PRESENTON_CACHE}/fastembed'
    export PRESENTON_FASTEMBED_ICON_CACHE_DIR='${PRESENTON_CACHE}/fastembed-icons'
    .venv/bin/python scripts/warm_fastembed_cache.py
  "

  say "Frontend Next.js et module d'export (plusieurs minutes)"
  run_as_presenton bash -c "
    set -euo pipefail
    ${export_env}
    cd '${PRESENTON_ROOT}'
    npm ci --no-fund --no-audit
    node scripts/sync-document-dependencies.cjs
    node scripts/sync-presentation-export.cjs
    node scripts/sync-presentation-export.cjs --check-only
    cd '${PRESENTON_ROOT}/servers/nextjs'
    CYPRESS_INSTALL_BINARY=0 npm ci --no-fund --no-audit
    npm run build
  "
  install -d -m 0755 -o "${PRESENTON_USER}" -g "${PRESENTON_USER}" "${PRESENTON_ROOT}/scripts"
  install -m 0755 -o "${PRESENTON_USER}" -g "${PRESENTON_USER}"     "${SCRIPT_DIR}/scripts/assemble-nextjs-standalone.sh" "${PRESENTON_ROOT}/scripts/assemble-nextjs-standalone.sh"
  run_as_presenton bash "${PRESENTON_ROOT}/scripts/assemble-nextjs-standalone.sh" "${PRESENTON_ROOT}"
}

install_units() {
  say "Services systemd et nginx"
  install -d -m 0755 "${PRESENTON_ROOT}/scripts"
  install -m 0755 -o "${PRESENTON_USER}" -g "${PRESENTON_USER}" \
    "${SCRIPT_DIR}/scripts/presenton-fastapi-start.sh" "${PRESENTON_ROOT}/scripts/presenton-fastapi-start.sh"
  install -m 0644 "${SCRIPT_DIR}"/systemd/presenton-fastapi.service \
    "${SCRIPT_DIR}"/systemd/presenton-mcp.service \
    "${SCRIPT_DIR}"/systemd/presenton-nextjs.service \
    "${SCRIPT_DIR}"/systemd/presenton.target /etc/systemd/system/
  local node_bin; node_bin="$(command -v node)"
  if [[ "${node_bin}" != "/usr/bin/node" ]]; then
    sed -i "s|^ExecStart=/usr/bin/node |ExecStart=${node_bin} |" /etc/systemd/system/presenton-nextjs.service
  fi
  # Copie de l'installeur pour les mises à jour / désinstallation futures
  install -d -m 0755 /opt/presenton-scripts
  if [[ "$(readlink -f "${SCRIPT_DIR}")" != "/opt/presenton-scripts/homelab" ]]; then
    rm -rf /opt/presenton-scripts/homelab
    mkdir -p /opt/presenton-scripts/homelab
    cp -a "${SCRIPT_DIR}/." /opt/presenton-scripts/homelab/
    rm -rf /opt/presenton-scripts/homelab/.git
  fi
  svc daemon-reload
}

start_services() {
  if [[ "${NO_START}" -eq 1 ]]; then
    echo "Services non démarrés (--no-start). Pour démarrer : systemctl enable --now presenton.target"
    return 0
  fi
  say "Démarrage des services"
  svc enable presenton.target >/dev/null 2>&1 || true
  svc restart presenton.target || warn "démarrage impossible (voir journalctl -u presenton-fastapi)."
}

# ------------------------------------------------------------------ actions
do_backup() {
  need_root backup
  mkdir -p "${BACKUP_DIR}"
  local out="${BACKUP_DIR}/presenton-$(date +%Y%m%d-%H%M%S).tar.gz"
  local paths=()
  [[ -d "${PRESENTON_DATA}/app_data" ]] && paths+=("${PRESENTON_DATA#/}/app_data")
  [[ -d "${ENV_DIR}" ]] && paths+=("${ENV_DIR#/}")
  [[ "${#paths[@]}" -gt 0 ]] || die "rien à sauvegarder."
  tar -C / -czf "${out}" "${paths[@]}"
  chmod 0600 "${out}"
  ok "sauvegarde : ${out}"
}

check_url() {
  local label="$1" url="$2" code
  code="$(curl -s -o /dev/null -m 8 -w '%{http_code}' "${url}" || true)"
  if [[ "${code}" =~ ^[23] ]]; then ok "${label} : ${url} (HTTP ${code})"; else warn "${label} : ${url} ne répond pas (HTTP ${code:-000})"; fi
}

do_check() {
  say "Vérification de l'installation"
  load_answers
  local f
  for f in "${PRESENTON_ROOT}/servers/fastapi/.venv/bin/python" \
           "${PRESENTON_ROOT}/servers/nextjs/.next-build/standalone/server.js" \
           "${PRESENTON_ROOT}/presentation-export/presenton-export-version.json" \
           "${ENV_FILE}" \
           /etc/systemd/system/presenton.target \
           /etc/nginx/sites-enabled/presenton; do
    if [[ -e "${f}" ]]; then ok "${f}"; else warn "manquant : ${f}"; fi
  done
  [[ -f "${PRESENTON_ROOT}/.homelab-version" ]] && ok "version installée : $(cat "${PRESENTON_ROOT}/.homelab-version")"
  if have_systemd; then
    local u
    for u in presenton-fastapi presenton-nextjs presenton-mcp nginx; do
      if systemctl is-active --quiet "${u}"; then ok "service ${u} actif"; else warn "service ${u} inactif"; fi
    done
  fi
  check_url "Interface (nginx)" "http://127.0.0.1:${PORT_CFG}/"
  if [[ -f "${PRESENTON_DATA}/app_data/templates/momentum/static/thumbnail.png" ]]; then
    check_url "Miniatures templates (nginx)" "http://127.0.0.1:${PORT_CFG}/app_data/templates/momentum/static/thumbnail.png"
  fi
  check_url "Backend" "http://127.0.0.1:8000/api/v1/auth/status"
  if [[ -f "${ENV_FILE}" ]]; then
    local ollama; ollama="$(grep -E '^OLLAMA_URL=' "${ENV_FILE}" | cut -d= -f2- || true)"
    [[ -n "${ollama}" ]] && check_url "Ollama" "${ollama}/api/tags"
  fi
  if [[ -e /etc/nginx/sites-enabled/comfyui-presenton ]]; then
    check_url "ComfyUI via proxy local" "http://127.0.0.1:8188/system_stats"
  fi
  grep -E '^(LLM|OLLAMA_URL|OLLAMA_MODEL|IMAGE_PROVIDER|COMFYUI_URL|DISABLE_IMAGE_GENERATION|PRESENTON_PUBLIC_URL|PRESENTON_COMMUNITY_ENABLED|DISABLE_ANONYMOUS_TRACKING)=' "${ENV_FILE}" 2>/dev/null | sed 's/^/    /' || true
  return 0
}

final_message() {
  echo
  echo "${C_GREEN}Installation terminée.${C_OFF}"
  echo
  echo "Ouvre ${PUBLIC_URL_CFG} dans ton navigateur et crée le compte administrateur."
  echo
  echo "Commandes utiles :"
  echo "  ./install.sh check        vérifier"
  echo "  ./install.sh configure    changer les adresses Ollama / ComfyUI"
  echo "  ./install.sh update       mettre à jour (après un git pull du dépôt)"
  echo "  ./install.sh backup       sauvegarder"
  echo "  ./install.sh uninstall    désinstaller"
  echo "  journalctl -u presenton-fastapi -u presenton-nextjs -u presenton-mcp -f"
  if [[ "${IMAGES_CFG}" != "none" ]]; then
    echo
    echo "Images : prépare les PC Windows avec le dossier comfyui/ (voir README, partie ComfyUI)."
  fi
}

do_install() {
  need_root install
  . /etc/os-release
  if [[ "${ID:-}" != "debian" || "${VERSION_ID:-}" != "13" ]]; then
    warn "cet installeur cible Debian 13 (Trixie). Système détecté : ${PRETTY_NAME:-inconnu}."
  fi
  [[ -f "${VENDOR_DIR}/servers/fastapi/server.py" ]] || die "vendor/presenton introuvable."
  collect_answers
  require_export_source
  install_packages
  create_user_and_dirs
  if [[ -f "${PRESENTON_DATA}/app_data/fastapi.db" ]]; then
    do_backup
  fi
  svc stop presenton.target >/dev/null 2>&1 || true
  copy_source
  build_app
  write_config
  install_units
  write_nginx_site
  start_services
  sleep 3
  do_check || true
  final_message
}

do_update() {
  need_root update
  [[ -f "${ENV_FILE}" ]] || die "Presenton n'est pas installé (pas de ${ENV_FILE}). Lance : ./install.sh install"
  load_answers
  require_export_source
  do_backup
  install_packages
  create_user_and_dirs
  svc stop presenton.target >/dev/null 2>&1 || true
  copy_source
  build_app
  install_units
  write_nginx_site
  start_services
  sleep 3
  do_check || true
  echo "Mise à jour terminée. Configuration et données conservées."
}

do_configure() {
  need_root configure
  [[ -f "${ENV_FILE}" ]] || die "Presenton n'est pas installé. Lance : ./install.sh install"
  id "${PRESENTON_USER}" >/dev/null 2>&1 || die "utilisateur ${PRESENTON_USER} absent."
  collect_answers
  fix_data_permissions
  write_config
  write_nginx_site
  svc restart presenton.target || true
  do_check || true
}

do_uninstall() {
  need_root uninstall
  say "Désinstallation de Presenton"
  if interactive; then
    ask_yes_no "Arrêter et supprimer les services, le code et la config ?" "n" || die "annulé."
  fi
  svc disable --now presenton.target >/dev/null 2>&1 || true
  svc stop presenton-fastapi presenton-nextjs presenton-mcp >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/presenton-fastapi.service /etc/systemd/system/presenton-mcp.service \
        /etc/systemd/system/presenton-nextjs.service /etc/systemd/system/presenton.target
  svc daemon-reload
  rm -f /etc/nginx/sites-enabled/presenton /etc/nginx/sites-available/presenton \
        /etc/nginx/sites-enabled/comfyui-presenton /etc/nginx/sites-available/comfyui-presenton \
        /etc/nginx/conf.d/presenton-maps.conf
  if command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then
    svc reload nginx >/dev/null 2>&1 || true
  fi
  rm -rf "${PRESENTON_ROOT}" /opt/presenton-scripts
  if [[ "${PURGE}" -eq 1 ]]; then
    rm -rf "${PRESENTON_DATA}" "${PRESENTON_CACHE}" "${ENV_DIR}"
    userdel "${PRESENTON_USER}" >/dev/null 2>&1 || true
    ok "données, caches et configuration supprimés."
  else
    ok "données conservées dans ${PRESENTON_DATA}, configuration dans ${ENV_DIR} (ajoute --purge pour tout effacer)."
  fi
  echo "Les paquets installés (nginx, Node.js, Chromium...) sont laissés en place."
}

menu() {
  echo "Installeur Presenton homelab (${PRESENTON_VERSION})"
  echo "  1) Installer"
  echo "  2) Mettre à jour"
  echo "  3) Changer les adresses (Ollama, ComfyUI, URL publique)"
  echo "  4) Vérifier"
  echo "  5) Sauvegarder"
  echo "  6) Désinstaller"
  echo "  q) Quitter"
  local choice=""
  read -r -p "Ton choix : " choice || true
  case "${choice}" in
    1) do_install ;;
    2) do_update ;;
    3) do_configure ;;
    4) need_root check; do_check ;;
    5) do_backup ;;
    6) do_uninstall ;;
    *) echo "Au revoir." ;;
  esac
}

ACTION=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    install|update|configure|check|backup|uninstall|menu) ACTION="$1" ;;
    --yes|-y) ASSUME_YES=1 ;;
    --no-start) NO_START=1 ;;
    --ollama-url) OPT_OLLAMA_URL="${2:-}"; shift ;;
    --ollama-model) OPT_OLLAMA_MODEL="${2:-}"; shift ;;
    --comfy-primary) OPT_COMFY_PRIMARY="${2:-}"; shift ;;
    --comfy-backup) OPT_COMFY_BACKUP="${2:-}"; shift ;;
    --no-images) OPT_NO_IMAGES=1 ;;
    --public-url) OPT_PUBLIC_URL="${2:-}"; shift ;;
    --port) OPT_PORT="${2:-}"; shift ;;
    --export-core-archive) OPT_EXPORT_ARCHIVE="${2:-}"; shift ;;
    --allow-export-download) ALLOW_EXPORT_DOWNLOAD=1 ;;
    --purge) PURGE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "option inconnue : $1 (voir --help)" ;;
  esac
  shift
done

case "${ACTION}" in
  install) do_install ;;
  update) do_update ;;
  configure) do_configure ;;
  check) need_root check; do_check ;;
  backup) do_backup ;;
  uninstall) do_uninstall ;;
  menu|"")
    if [[ -t 0 ]]; then menu; else usage; fi ;;
esac
