# Guide technique — Presenton v0.9.13-beta sans Docker sur Debian 13

Ce guide complète le [tutoriel](../README.md). Il décrit ce que fait l’installeur, où se trouvent les fichiers, et comment intervenir à la main.

**Licences.** Le code de Presenton inclus dans `vendor/presenton` est un projet tiers sous Apache License 2.0, modifié pour le homelab (voir [NOTICE-HOMELAB.md](../NOTICE-HOMELAB.md)). Les scripts de ce dépôt sont sous licence MIT.

## 1. Architecture

| Élément | Rôle | Écoute |
| --- | --- | --- |
| nginx `presenton` | Porte d’entrée, sert aussi `/app_data` et `/static` | `0.0.0.0:5001` |
| `presenton-nextjs` | Interface Next.js (serveur standalone) | `127.0.0.1:3000` |
| `presenton-fastapi` | Backend, génération, export | `127.0.0.1:8000` |
| `presenton-mcp` | Serveur MCP | `127.0.0.1:8001` |
| nginx `comfyui-presenton` | Proxy local vers les PC ComfyUI (principal + secours) | `127.0.0.1:8188` |

Les trois services Presenton sont regroupés sous `presenton.target`.

## 2. Fichiers installés

| Chemin | Contenu |
| --- | --- |
| `/opt/presenton` | Code, environnements Python et Node, build Next.js |
| `/opt/presenton/presentation-export` | Module d’export `@presenton/export-core` |
| `/opt/presenton-scripts/homelab` | Copie de l’installeur et de ses fichiers |
| `/etc/presenton/presenton.env` | Configuration (droits 0640, `root:presenton`) |
| `/etc/presenton/installer.conf` | Réponses données à l’installeur |
| `/etc/presenton/comfyui-workflow.json` | Workflow ComfyUI (format API, SDXL Turbo) |
| `/var/lib/presenton/app_data` | Base SQLite `fastapi.db`, `userConfig.json`, images, exports, galerie locale |
| `/var/cache/presenton` | Caches FastEmbed / Hugging Face |
| `/var/backups/presenton` | Sauvegardes faites par `install.sh backup` |
| `/etc/systemd/system/presenton-*` | Unités systemd |
| `/etc/nginx/sites-available/presenton` | Site nginx |
| `/etc/nginx/sites-available/comfyui-presenton` | Proxy ComfyUI (si des IP ont été données) |

## 3. Commandes de l’installeur

```bash
./install.sh                 # menu
./install.sh install         # installation, questions si terminal
./install.sh install --yes   # sans questions
./install.sh update          # sauvegarde, remplace le code, recompile
./install.sh configure       # change Ollama, modèle, ComfyUI, URL publique, port
./install.sh check           # vérifie fichiers, services, connexions
./install.sh backup          # archive données + configuration
./install.sh uninstall       # retire services, code, nginx ; garde les données
./install.sh uninstall --purge
```

Options : `--ollama-url`, `--ollama-model`, `--comfy-primary`, `--comfy-backup`, `--no-images`, `--public-url`, `--port`, `--export-core-archive`, `--allow-export-download`, `--no-start`, `--yes`.

Sans terminal (par exemple dans un script), aucune question n’est posée : les valeurs par défaut ou les options sont utilisées.

## 4. Étapes réalisées par l’installation

1. Paquets : `nginx fontconfig imagemagick zstd`, polices Liberation et Noto (dont CJK et emoji), `tesseract-ocr` (eng, fra), `chromium`, outils de compilation.
2. Node.js 22 via NodeSource si le Node présent est plus ancien que 22. npm est mis à jour vers 11.x seulement s’il est plus ancien.
3. `uv` dans `/usr/local/bin`, puis Python 3.11 géré par `uv`.
4. Copie de `vendor/presenton` vers `/opt/presenton` (les `node_modules`, `presentation-export`, `document-extraction-liteparse` et `.cache` existants sont conservés lors d’une mise à jour).
5. Backend : `uv sync --frozen --no-dev`, modèle spaCy `en_core_web_sm` 3.8.0, `scripts/warm_fastembed_cache.py`.
6. Racine : `npm ci`, `sync-document-dependencies.cjs` (LiteParse), `sync-presentation-export.cjs` (export-core 1.1.2).
7. Frontend : `npm ci`, `npm run build`, puis assemblage standalone (`scripts/assemble-nextjs-standalone.sh`).
8. Configuration, unités systemd, nginx, démarrage.

LibreOffice n’est pas nécessaire : l’export passe par Chromium, ImageMagick et le module d’export.

## 5. Configuration

Valeurs écrites par l’installeur dans `/etc/presenton/presenton.env` :

```bash
LLM=ollama
OLLAMA_URL=http://IP_OLLAMA:11434
OLLAMA_MODEL=qwen3.5:9b
MEM0_LLM_BASE_URL=http://IP_OLLAMA:11434
MEM0_LLM_MODEL=qwen3.5:9b
START_OLLAMA=false
IMAGE_PROVIDER=comfyui
COMFYUI_URL=http://127.0.0.1:8188
PRESENTON_PUBLIC_URL=http://IP_PRESENTON:5001
PRESENTON_COMMUNITY_ENABLED=false
DISABLE_ANONYMOUS_TRACKING=true
```

Avec `--no-images`, l’installeur écrit `DISABLE_IMAGE_GENERATION=true`.

Règles pour `OLLAMA_URL` : pas de slash final, pas de suffixe `/api`, pas de paramètres. Un préfixe de chemin est accepté. Les redirections HTTP ne sont pas suivies.

`configure` ne modifie que ces réglages réseau et garde le reste du fichier. Une copie `.bak-DATE` est créée avant chaque modification.

Après une modification manuelle : `systemctl restart presenton.target`.

## 6. ComfyUI

Toutes les commandes de ce guide se lancent **en root**.

### Installeur Windows

`comfyui/install-comfyui-windows.bat` (double-clic) demande l'élévation administrateur puis lance `comfyui/install-comfyui-windows.ps1` avec `-ExecutionPolicy Bypass`. Le `.ps1` est en UTF-8 avec BOM et fins de ligne CRLF, pour Windows PowerShell 5.1.

Ce qu'il fait :

1. Vérifie les droits administrateur et se relance en administrateur si besoin.
2. Détecte le GPU avec `nvidia-smi` (nom, mémoire, pilote).
3. Vérifie Git (installation proposée via `winget` s'il manque) et installe `uv` (script officiel Astral, sinon `winget`).
4. Installe Python 3.12 avec `uv` et crée `.venv` dans le dossier d'installation, sans utiliser le Python du système.
5. Clone `https://github.com/comfyanonymous/ComfyUI.git` (ou `git pull --ff-only` s'il existe déjà).
6. Installe `torch==2.9.1`, `torchvision==0.24.1`, `torchaudio==2.9.1` depuis `https://download.pytorch.org/whl/cu128`. Ces roues Windows pour Python 3.12 existent sur cet index, et CUDA 12.8 prend en charge Ampere (sm_86, RTX 30xx) et Blackwell (sm_120, RTX 50xx). Puis `requirements.txt` de ComfyUI, puis réinstallation de PyTorch cu128 au cas où une dépendance l'aurait remplacé. Affiche la version, la disponibilité CUDA et la liste des architectures.
7. Télécharge `sd_xl_turbo_1.0_fp16.safetensors` depuis Hugging Face dans `models\checkpoints\` avec `curl.exe` (reprise `-C -`, ignoré si déjà présent, refusé si moins de 6 Go).
8. Génère `run-comfyui-lan.bat` et `run-comfyui-lan-debug.bat`, qui lancent `main.py --listen 0.0.0.0 --port <port>` avec le Python du `.venv`.
9. Crée la règle de pare-feu entrante TCP sur le port choisi, limitée à l'IP du serveur Presenton si elle est donnée, sinon au sous-réseau local calculé (avec avertissement).
10. Propose une tâche planifiée « ComfyUI Presenton » au démarrage de Windows (compte SYSTEM) ou à l'ouverture de session.
11. Lance ComfyUI, attend `http://127.0.0.1:<port>/system_stats`, et affiche les adresses IPv4 du PC.

Paramètres : `-InstallDir`, `-PresentonIP`, `-Port`, `-SkipModel`, `-SkipAutostart`, `-Autostart startup|logon`, `-Update`, `-Uninstall`, `-Yes` (aucune question).

`-Update` fait `git pull`, réinstalle PyTorch et les dépendances, et garde la tâche planifiée existante. `-Uninstall` supprime la tâche planifiée et les règles de pare-feu, puis demande confirmation avant de supprimer le dossier. Les choix sont mémorisés dans `<InstallDir>\.comfyui-presenton-install.json`. Journal : `%TEMP%\comfyui-presenton-install.log`.

### Installation manuelle (version portable)

Les scripts Windows sont dans `comfyui/` : `run-comfyui-lan.bat`, `run-comfyui-lan-debug.bat`, `install-firewall-lan.ps1`, `install-autostart-task.ps1`. Le workflow est `comfyui/sdxl-turbo-api-workflow.json`.

Le proxy local est généré par l’installeur :

```nginx
upstream comfyui_presenton {
  server IP_5070TI:8188 max_fails=2 fail_timeout=15s;
  server IP_3070TI:8188 backup;
}
```

Pourquoi actif/passif et pas de répartition : Presenton n’a qu’une seule `COMFYUI_URL` et enchaîne `POST /prompt`, `GET /history/{id}` puis `GET /view` sur la même instance. L’historique et les images sont locaux à chaque ComfyUI ; une répartition enverrait `/history` vers l’autre PC.

Pour changer les IP : `./install.sh configure --comfy-primary IP_5070TI --comfy-backup IP_3070TI`.

## 7. Mises à jour

```bash
cd presenton-homelab-sans-docker
git pull
./install.sh update
```

La version 0.9.13 refuse au démarrage les anciens schémas de base qu’elle ne reconnaît pas : la sauvegarde automatique faite par `update` permet de revenir en arrière.

Restaurer une sauvegarde :

```bash
systemctl stop presenton.target
tar -C / -xzf /var/backups/presenton/presenton-AAAAMMJJ-HHMMSS.tar.gz
systemctl start presenton.target
```

## 8. Compte administrateur

Créé au premier affichage dans le navigateur, ou automatiquement si `AUTH_USERNAME` et `AUTH_PASSWORD` sont définis dans le `.env`. Mot de passe oublié : `RESET_AUTH=true`, redémarrage, puis remettre `false`.

## 9. Dépannage

- Logs : `journalctl -u presenton-fastapi -u presenton-nextjs -u presenton-mcp -e`
- nginx : `nginx -t`, `ss -lptn | grep -E '5001|8188'`
- Backend : `curl -s http://127.0.0.1:8000/api/v1/auth/status`
- Le tableau de dépannage du tutoriel couvre les cas courants.

## 10. Vérifications faites sur une machine de test Debian 13

Voir le README du dépôt et `NOTICE-HOMELAB.md`. La génération réelle d’une présentation avec Ollama et ComfyUI dépend du matériel et n’a pas été testée sur la machine de préparation.
