# Installer Presenton sur un homelab, sans Docker — installeur complet

Un tutoriel pas à pas pour installer **Presenton**, un générateur de présentations par IA (open source, dans l’esprit de Gamma, Canva ou Beautiful.ai). Ici, on l’installe **directement** sur un serveur **Debian 13**, sans Docker.

Ce dépôt contient un **installeur complet** : le code de Presenton **v0.9.13-beta** est déjà inclus (dossier `vendor/presenton`) et déjà modifié pour le homelab. L’installation ne clone donc pas le code ailleurs.

Tu n’as pas besoin d’être expert. Chaque idée un peu technique est expliquée la première fois qu’elle apparaît. En revanche, ce n’est pas un jouet : tu vas vraiment installer un service sur une machine, et (si tu veux des images générées) brancher d’autres PC du réseau.

> **Presenton est un projet tiers**, publié sous licence Apache 2.0. Le texte de la licence et les mentions des bibliothèques utilisées sont conservés dans `vendor/presenton/LICENSE` et `vendor/presenton/NOTICE`. Les modifications faites dans cette version sont listées dans [NOTICE-HOMELAB.md](NOTICE-HOMELAB.md). Les scripts et le tutoriel de ce dépôt sont sous licence [MIT](LICENSE).

Si tu veux le détail technique, va voir le [guide technique](docs/INSTALL-TECHNIQUE.md).

---

## Sommaire

1. [Ce que tu vas construire](#1-ce-que-tu-vas-construire)
2. [Les mots à connaître](#2-les-mots-à-connaître)
3. [Ce dont tu as besoin](#3-ce-dont-tu-as-besoin)
4. [Avant de commencer](#4-avant-de-commencer)
5. [Étape 1 — Récupérer ce dépôt](#étape-1--récupérer-ce-dépôt)
6. [Étape 2 — Lancer l’installeur](#étape-2--lancer-linstalleur)
7. [Étape 3 — Vérifier](#étape-3--vérifier)
8. [Étape 4 — Préparer ComfyUI sur les PC Windows (optionnel)](#étape-4--préparer-comfyui-sur-les-pc-windows-optionnel)
9. [Étape 5 — Créer ta première présentation](#étape-5--créer-ta-première-présentation)
10. [Les fonctions en plus de cette version](#10-les-fonctions-en-plus-de-cette-version)
11. [Commandes utiles au quotidien](#11-commandes-utiles-au-quotidien)
12. [Dépannage](#12-dépannage)
13. [Licences et origine](#licences-et-origine)

---

## 1. Ce que tu vas construire

Presenton n’est pas un seul programme. Plusieurs petits services travaillent ensemble, derrière une porte d’entrée unique.

```mermaid
flowchart LR
  Nav["Ton navigateur"] -->|"port 5001"| Nginx["nginx<br/>porte d'entrée"]
  Nginx --> Next["Next.js<br/>l'interface web"]
  Nginx --> API["FastAPI<br/>le cerveau / l'API"]
  API -->|"texte des slides"| Ollama["Ollama<br/>http://IP_OLLAMA:11434"]
  API -->|"images des slides"| Proxy["nginx ComfyUI<br/>en local, port 8188"]
  Proxy -->|"prioritaire"| GPU1["PC Windows<br/>RTX 5070 Ti"]
  Proxy -->|"secours si le 1er est éteint"| GPU2["PC Windows<br/>RTX 3070 Ti"]
```

En résumé :

- **Presenton** tourne sur un serveur Debian 13. Tu l’ouvres dans le navigateur, en général à l’adresse `http://IP_PRESENTON:5001`.
- **Ollama** écrit le texte des diapositives. Il peut être sur la même machine ou sur une autre, sur le réseau local.
- **ComfyUI** (optionnel) dessine les images, de préférence sur un PC Windows avec une carte graphique NVIDIA. S’il y en a deux, le premier (ici une RTX 5070 Ti) est utilisé en priorité ; le second (une RTX 3070 Ti) prend le relais seulement si le premier est éteint.

Tu n’es pas obligé d’avoir les deux PC Windows pour commencer.

### Ce qui change par rapport à la version d’origine

- Aucun lien, bouton ou option vers le site, la documentation, le Discord ou le compte cloud de l’éditeur de Presenton.
- Pas de galerie « Community » en ligne, pas de statistiques d’usage (télémétrie).
- Trois fonctions ajoutées, qui marchent en local : **Importer un PPTX** pour le modifier avec l’IA, une **galerie locale** de tes designs, et un **espace de test de l’API** (voir [partie 10](#10-les-fonctions-en-plus-de-cette-version)).

---

## 2. Les mots à connaître

| Mot | Ce que ça veut dire |
| --- | --- |
| **Terminal** | Une fenêtre où tu tapes des **commandes**, au lieu de cliquer. Sur Debian, tu peux l’ouvrir depuis le menu, ou te connecter à distance avec SSH (PuTTY sous Windows). |
| **root** | Le compte administrateur de Debian. Dans un conteneur LXC Proxmox, tu es souvent déjà `root` (l’invite se termine par `#`). Sinon, tape `su -` et donne le mot de passe root. Il n’y a rien d’autre à installer pour avoir les droits administrateur. |
| **Adresse IP** | Le « numéro de rue » d’un ordinateur sur le réseau, par exemple `192.168.1.10`. Dans ce tutoriel, les mots en majuscules comme `IP_OLLAMA` sont des **placeholders** : tu les remplaces par ta vraie valeur. |
| **Port** | Comme le numéro d’appartement à cette adresse. Presenton écoute sur le port **5001**, Ollama sur **11434**, ComfyUI sur **8188**. |
| **127.0.0.1** | Aussi appelé *localhost* : « cette machine-ci ». |
| **Service systemd** | Un programme que Debian démarre tout seul au démarrage et relance s’il plante. |
| **nginx** | Un serveur web qui sert de porte d’entrée et répartit les demandes vers les bons services. |
| **Ollama** | Un programme qui fait tourner des modèles d’IA de texte sur ton réseau. |
| **ComfyUI** | Un programme qui génère des images avec une carte graphique. |

---

## 3. Ce dont tu as besoin

- Un serveur ou un conteneur sous **Debian 13** (Trixie), architecture amd64. Toutes les commandes de ce tutoriel se lancent en **root**.
- Une connexion Internet **pendant** l’installation (paquets Debian, Node.js, Python, bibliothèques). Prévois environ **6 Go** d’espace disque libre.
- Environ **4 Go de RAM** pour Presenton tout seul, **8 Go ou plus** si Ollama tourne sur la même machine.
- Un peu de temps : compte **20 à 40 minutes**, surtout pour la compilation de l’interface.
- Le module d’export `presenton-export-core-opensource-1.1.2.tgz` (sert aux exports PPTX/PDF). Il n’est **pas** inclus dans ce dépôt (voir [NOTICE-HOMELAB.md](NOTICE-HOMELAB.md)). Tu peux soit le fournir avec `--export-core-archive`, soit autoriser son téléchargement unique avec `--allow-export-download`.

Optionnel, mais recommandé :

- Un serveur **Ollama** déjà installé, avec le modèle `qwen3.5:9b`. Adresse : `http://127.0.0.1:11434` s’il est sur la même machine, sinon `http://IP_OLLAMA:11434`. Si Ollama est derrière un proxy qui ajoute un chemin, ce chemin est accepté, mais **sans slash à la fin**.
- Pour les images : un ou deux PC sous **Windows 11 Pro** avec une carte NVIDIA (par exemple une RTX 5070 Ti en principal et une RTX 3070 Ti en secours), avec un pilote NVIDIA récent (série 580 ou plus pour une 5070 Ti).

> **Attention :** n’expose pas Presenton, Ollama ou ComfyUI directement sur Internet sans protection (pare-feu, HTTPS, mot de passe). Ce guide est pensé pour un **réseau local**.

---

## 4. Avant de commencer

- Si le serveur n’est pas le tien, demande à la personne qui le gère **avant** d’installer quoi que ce soit.
- Note l’IP de la machine Presenton, celle d’Ollama, et éventuellement celles des deux PC GPU.
- Idéalement, réserve une IP fixe à chaque machine dans ta box.
- Vérifie que le port **5001** est libre sur le serveur Presenton.

---

## Étape 1 — Récupérer ce dépôt

Sur la machine Debian 13, ouvre un terminal :

```bash
apt-get update
apt-get install -y git
cd /root
git clone https://github.com/fredcolinlux/presenton-homelab-sans-docker.git
cd presenton-homelab-sans-docker
ls
```

**Tu dois voir :** `install.sh`, `presenton.env.example`, `vendor`, `nginx`, `systemd`, `scripts`, `comfyui`, `docs`, `README.md`, `NOTICE-HOMELAB.md` et `LICENSE`.

> Le dossier `vendor` est gros (environ 330 Mo) parce qu’il contient tout le code de Presenton. C’est normal que le téléchargement prenne un peu de temps.

---

## Étape 2 — Lancer l’installeur

### La façon simple : répondre aux questions

```bash
./install.sh install
```

L’installeur te pose quelques questions. Appuie sur **Entrée** pour garder la valeur entre crochets :

1. **Adresse d’Ollama** — par défaut `http://127.0.0.1:11434`. Si Ollama est sur une autre machine : `http://IP_OLLAMA:11434`.
2. **Modèle texte** — par défaut `qwen3.5:9b`.
3. **Images avec ComfyUI ?** — réponds `o` si tu as un PC Windows avec ComfyUI, sinon `n` (tu pourras l’ajouter plus tard).
4. **IP du PC principal (RTX 5070 Ti)** et **IP du PC de secours (RTX 3070 Ti)** — laisse vide si tu ne les connais pas encore.
5. **Adresse où tu ouvriras Presenton** — par défaut `http://IP_PRESENTON:5001`.
6. **Module d’export** — si tu ne l’as pas fourni, il te demande s’il peut le télécharger une fois.

Puis il affiche un résumé et demande confirmation.

### La façon rapide : sans questions

```bash
./install.sh install --yes \
  --ollama-url http://IP_OLLAMA:11434 \
  --ollama-model qwen3.5:9b \
  --comfy-primary IP_5070TI \
  --comfy-backup IP_3070TI \
  --public-url http://IP_PRESENTON:5001 \
  --allow-export-download
```

Sans PC d’images, remplace les options `--comfy-*` par `--no-images`. Si tu as déjà le fichier d’export, utilise `--export-core-archive /chemin/presenton-export-core-opensource-1.1.2.tgz` au lieu de `--allow-export-download`.

### Ce que fait l’installeur, dans l’ordre

1. Installe les paquets Debian (nginx, Chromium, ImageMagick, polices, Tesseract…), Node.js 22 et `uv`.
2. Crée l’utilisateur système `presenton` et les dossiers `/opt/presenton`, `/var/lib/presenton`, `/var/cache/presenton`, `/etc/presenton`.
3. Copie le code déjà modifié depuis `vendor/presenton`.
4. Installe Python 3.11 et les bibliothèques du backend, puis le modèle de langue spaCy.
5. Prépare le module d’export, installe les dépendances et compile l’interface Next.js.
6. Écrit `/etc/presenton/presenton.env` avec tes réponses (Ollama, `qwen3.5:9b`, ComfyUI via `127.0.0.1:8188`, galerie Community et télémétrie désactivées).
7. Installe les services systemd (`presenton-fastapi`, `presenton-nextjs`, `presenton-mcp`) et le site nginx sur le port 5001.
8. Si tu as donné l’IP du PC principal, crée le proxy ComfyUI local `127.0.0.1:8188` (principal, puis secours).
9. Démarre tout et lance une vérification.

À la fin, il garde une copie de lui-même dans `/opt/presenton-scripts/homelab`, pour que tu puisses lancer `/opt/presenton-scripts/homelab/install.sh check` même si tu as supprimé le dossier du dépôt.

---

## Étape 3 — Vérifier

```bash
./install.sh check
```

**Tu dois voir :** des lignes `[OK]` pour les fichiers, les services `presenton-fastapi`, `presenton-nextjs`, `presenton-mcp` et `nginx`, l’interface sur le port 5001, et Ollama.

Puis ouvre `http://IP_PRESENTON:5001` dans ton navigateur et crée le compte administrateur (au moins 3 caractères pour le nom, 8 pour le mot de passe).

Pour vérifier qu’Ollama répond, depuis le serveur Presenton :

```bash
curl -sS -m 10 http://IP_OLLAMA:11434/api/tags
```

**Tu dois voir :** un texte JSON qui commence par `{"models":[`. Si `qwen3.5:9b` n’y est pas, installe-le sur la machine Ollama : `ollama pull qwen3.5:9b`.

---

## Étape 4 — Préparer ComfyUI sur les PC Windows (optionnel)

L’idée : les PC Windows font tourner ComfyUI sur le port 8188. Sur le serveur Presenton, nginx écoute en local sur `127.0.0.1:8188` et envoie le travail vers la 5070 Ti en priorité, ou vers la 3070 Ti si la première ne répond pas. On ne répartit pas les images entre les deux cartes : Presenton doit récupérer chaque image sur **la même** machine qui l’a produite.

Le modèle utilisé est **SDXL Turbo** : rapide, et il tient dans les 8 Go de VRAM d’une 3070 Ti.

### Sur chaque PC Windows 11 : la façon simple (installeur)

Le dossier `comfyui/` contient un installeur Windows qui fait tout à ta place : il installe Git (si besoin), `uv`, un Python 3.12 réservé à ComfyUI (même si ton PC a Python 3.14), ComfyUI, PyTorch pour cartes NVIDIA (RTX 30xx et RTX 50xx), le modèle SDXL Turbo, le pare-feu et le démarrage automatique.

1. Installe un **pilote NVIDIA récent** (série 580 ou plus pour une RTX 5070 Ti).
2. Copie le dossier `comfyui/` du dépôt sur le PC Windows.
3. Double-clique sur **`install-comfyui-windows.bat`** et accepte la demande de droits administrateur.
4. Réponds aux questions (Entrée = valeur proposée) :
   - dossier d'installation (par défaut `C:\AI\ComfyUI`) ;
   - port (par défaut `8188`) ;
   - **IP du serveur Presenton** : donne-la pour que le pare-feu n'autorise que ce serveur. Si tu laisses vide, tout le réseau local est autorisé (un avertissement s'affiche).
5. Attends la fin. Le modèle fait environ 6,9 Go, donc le téléchargement peut être long.

**Tu dois voir :** `ComfyUI répond sur http://127.0.0.1:8188/system_stats`, puis **l'adresse IPv4 de ce PC**. Note-la : c'est `IP_5070TI` ou `IP_3070TI`.

Autres commandes, dans un terminal ouvert dans le dossier `comfyui/` :

```powershell
.\install-comfyui-windows.bat -Update
.\install-comfyui-windows.bat -Uninstall
.\install-comfyui-windows.bat -InstallDir D:\IA\ComfyUI -PresentonIP IP_PRESENTON -SkipAutostart
```

### Sur chaque PC Windows 11 : la façon manuelle (version portable)

Si tu préfères la version portable de ComfyUI :

1. Installe un **pilote NVIDIA récent** (série 580 ou plus pour une RTX 5070 Ti).
2. Télécharge le **portable NVIDIA** depuis les [releases ComfyUI](https://github.com/comfyanonymous/ComfyUI/releases) (fichier du style `ComfyUI_windows_portable_nvidia…`). Extrais-le, par exemple dans `C:\AI\ComfyUI_windows_portable`.
3. Télécharge `sd_xl_turbo_1.0_fp16.safetensors` depuis [stabilityai/sdxl-turbo](https://huggingface.co/stabilityai/sdxl-turbo/blob/main/sd_xl_turbo_1.0_fp16.safetensors) et place-le dans `ComfyUI\models\checkpoints\` **sur chaque PC**.
4. Depuis ce dépôt, copie à la **racine** du portable (à côté de `python_embeded`) :
   - `comfyui/run-comfyui-lan.bat`
   - `comfyui/run-comfyui-lan-debug.bat`
   - `comfyui/install-firewall-lan.ps1`
   - `comfyui/install-autostart-task.ps1`
5. Double-clique sur `run-comfyui-lan-debug.bat`. **Tu dois voir :** ComfyUI démarrer, et l’interface répondre sur `http://127.0.0.1:8188` dans le navigateur **de ce PC**.
6. Ouvre **PowerShell en administrateur**, dans le dossier du portable :

```powershell
powershell -ExecutionPolicy Bypass -File .\install-firewall-lan.ps1
```

   Par défaut, le port 8188 n’est autorisé que depuis `192.168.1.0/24`. Adapte avec `-RemoteAddress "TA.PLAGE.0.0/24"`.

7. Pour lancer ComfyUI au démarrage de Windows :

```powershell
powershell -ExecutionPolicy Bypass -File .\install-autostart-task.ps1
Start-ScheduledTask -TaskName "ComfyUI Presenton"
```

8. Donne à chaque PC une **IP fixe** (ou une réservation DHCP).

> **Attention :** ComfyUI écoute sur toutes les interfaces (`--listen 0.0.0.0`) pour que le serveur Presenton puisse l’atteindre. N’ouvre **pas** le port 8188 sur Internet.

### Sur le serveur Presenton

Si tu n’avais pas donné les IP pendant l’installation, fais-le maintenant :

```bash
./install.sh configure --comfy-primary IP_5070TI --comfy-backup IP_3070TI
```

Puis teste :

```bash
curl -sS -m 5 http://IP_5070TI:8188/system_stats
curl -sS -m 5 http://IP_3070TI:8188/system_stats
curl -sS -m 5 http://127.0.0.1:8188/system_stats
IP_5070TI=192.168.1.10 IP_3070TI=192.168.1.11 ./comfyui/test-comfyui-from-presenton.sh
```

**Tu dois voir :** du JSON avec des infos sur le GPU, pas une erreur de connexion.

---

## Étape 5 — Créer ta première présentation

1. Dans l’interface, clique sur **Créer** (ou équivalent) et écris ton sujet, par exemple « Les volcans ».
2. Choisis le nombre de diapositives, la langue et un modèle de mise en page.
3. Vérifie le plan proposé, puis lance la génération.
4. Tu peux ensuite modifier les textes, changer les images, et exporter en **PPTX** ou **PDF**.

La première génération peut être lente (chargement du modèle Ollama, puis de ComfyUI).

---

## 10. Les fonctions en plus de cette version

- **Importer un PPTX** : dans la barre latérale, ouvre **Importer PPTX**, dépose un fichier `.pptx`, vérifie les polices si besoin, puis l’éditeur s’ouvre. Tu peux ensuite demander des modifications à l’assistant, qui utilise ton Ollama local.
- **Galerie locale** : page **Galerie locale** (`/local-gallery`). Enregistre une de tes présentations comme design ou comme prompt, puis crée-en une copie modifiable plus tard. Tout reste sur ton serveur.
- **Espace de test de l’API** : page **API Playground** (`/api-playground`). Elle liste les routes de ton serveur, envoie la requête et prépare les exemples `curl` et Python. Rien n’est chargé depuis l’extérieur.

Nouveautés de la version 0.9.13 : interface aussi en allemand et en arabe, recherche d’icônes qui marche hors ligne, aperçu des diapositives pendant la création d’un modèle, corrections d’export et d’Ollama.

---

## 11. Commandes utiles au quotidien

```bash
# Vérifier l'installation
./install.sh check

# Changer l'adresse d'Ollama, du modèle ou des PC ComfyUI
./install.sh configure

# Sauvegarder les données et la configuration (dans /var/backups/presenton)
./install.sh backup

# Mettre à jour avec une nouvelle version de ce dépôt
git pull
./install.sh update

# Désinstaller (garde tes présentations)
./install.sh uninstall
# Désinstaller et tout effacer (données, configuration)
./install.sh uninstall --purge

# État et logs
systemctl status presenton.target presenton-fastapi presenton-nextjs presenton-mcp nginx
journalctl -u presenton-fastapi -u presenton-nextjs -u presenton-mcp -f
systemctl restart presenton.target
```

`update` fait d’abord une sauvegarde, remplace le code par celui du dépôt, recompile, et garde ta configuration et tes présentations.

---

## 12. Dépannage

| Tu vois… | Quoi vérifier |
| --- | --- |
| `Permission denied` ou le script refuse de démarrer | Lance-le en **root**, depuis le dossier du dépôt. |
| `le module d'export ... n'est pas fourni` | Ajoute `--export-core-archive FICHIER` ou `--allow-export-download` (voir partie 3). |
| `vendor/presenton introuvable` | Le dépôt n’est pas complet : refais le `git clone` (pas un simple téléchargement partiel). |
| `requires-python >=3.11,<3.12` | Il faut Python 3.11 via `uv` (l’installeur s’en charge). |
| Erreur pendant le build de l’interface | Il faut Node 22. Relance `./install.sh install`. |
| `nginx -t` échoue / port déjà utilisé | Un autre site écoute sur 5001 : `./install.sh configure --port 5002`. |
| Les services sont `failed` | `journalctl -u presenton-fastapi -u presenton-nextjs -u presenton-mcp -e` |
| La page ne s’affiche pas depuis un autre PC | `ss -lptn \| grep 5001`, le pare-feu, et `PRESENTON_PUBLIC_URL`. |
| Ollama ne répond pas | Mauvaise IP, Ollama éteint, pare-feu. Teste `curl http://IP_OLLAMA:11434/api/tags`. Pas de slash final dans l’adresse. |
| Le texte échoue | Le modèle n’est pas téléchargé (`ollama pull qwen3.5:9b`). |
| Images en échec | ComfyUI pas lancé avec `--listen 0.0.0.0`, pare-feu Windows, IP changée, ou checkpoint absent. |
| Le proxy local `127.0.0.1:8188` ne répond pas | Les IP ComfyUI n’ont pas été données : `./install.sh configure --comfy-primary IP_5070TI`. |
| Export PDF / PPTX qui plante | Chromium et polices installés ? `PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium` ? Assez de RAM ? |
| Mot de passe oublié | Mets `RESET_AUTH=true` dans `/etc/presenton/presenton.env`, redémarre, puis remets `false`. |

---

## Licences et origine

- **Presenton** : projet tiers, sous licence Apache 2.0. Le code inclus dans `vendor/presenton` est une version modifiée de Presenton v0.9.13-beta ; voir [NOTICE-HOMELAB.md](NOTICE-HOMELAB.md), `vendor/presenton/LICENSE` et `vendor/presenton/NOTICE`.
- **Ce dépôt** (tutoriel, installeur, fichiers systemd, nginx et ComfyUI) : licence [MIT](LICENSE).
- ComfyUI, Ollama, SDXL Turbo et les autres outils cités restent la propriété de leurs auteurs, chacun avec sa propre licence.

Bonne install, et bonnes présentations.
