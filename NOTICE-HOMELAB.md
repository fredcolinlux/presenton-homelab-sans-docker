# Notice — version homelab de Presenton

## Origine et licence

Le dossier `vendor/presenton` contient le code source de **Presenton**, version **v0.9.13-beta**, un projet tiers publié sous **Apache License 2.0**.

- Licence : `vendor/presenton/LICENSE`
- Mentions des bibliothèques tierces : `vendor/presenton/NOTICE` (et `vendor/presenton/servers/fastapi/NOTICE`)

Conformément à la section 4 de la licence Apache 2.0, les fichiers modifiés portent la mention des changements ci-dessous.

## Modifications apportées (décembre 2026)

1. **Retrait des liens, options et appels vers les services de l’éditeur** (correctif `0001`, déjà appliqué dans `vendor/presenton`) :
   - bouton « Star » et appel `/api/github-stars` vers l’API GitHub de l’éditeur ;
   - liens vers le site, la documentation, le Discord et la page de téléchargement de l’éditeur ;
   - connexion au compte cloud et relais vers le cloud ;
   - galerie « Community » en ligne (toujours désactivée dans le code) ;
   - télémétrie Mixpanel (jamais initialisée).
   - En plus, dans cette version embarquée : les valeurs par défaut qui pointaient vers l’API cloud ont été vidées (`servers/fastapi/utils/get_env.py`, `servers/fastapi/services/community_presentations.py`), et le lien affiché par la bannière de démarrage en mode développement a été retiré (`scripts/presenton-terminal-banner.mjs`).
2. **Fonctions locales ajoutées** (correctif `0002`, déjà appliqué) :
   - import d’un fichier PPTX pour le modifier dans l’éditeur avec l’IA locale ;
   - galerie locale des designs et prompts (`/local-gallery`) ;
   - espace de test de l’API locale (`/api-playground`).
3. **Module d’export** (`scripts/sync-presentation-export.cjs`) : le script n’installe plus `@presenton/export-core` par téléchargement, sauf si `HOMELAB_ALLOW_EXPORT_DOWNLOAD=1` ou si une archive locale est donnée avec `EXPORT_CORE_ARCHIVE`.
4. **Fichiers retirés**, inutiles pour une installation serveur : application de bureau Electron (sauf `electron/resources/document-extraction`, utilisé par l’analyse de documents), documentation et images du README d’origine, outils de test, fichiers Docker et CI.
5. `vendor/presenton/.gitignore` : la ligne qui ignorait `servers/fastapi/fastembed_cache/` a été retirée pour inclure le modèle d’icônes fourni avec le code.

## Module d’export `@presenton/export-core`

Presenton a besoin de `@presenton/export-core` 1.1.2 (édition « opensource », fichier `presenton-export-core-opensource-1.1.2.tgz`) pour les exports PPTX et PDF.

Ce paquet **n’est pas inclus** dans ce dépôt. Il est distribué seulement sous forme d’archive compilée et obfusquée. Cette archive ne contient pas de fichier de licence pour le paquet lui-même (seulement `LICENSE-sfntly`, qui concerne une bibliothèque tierce), et le dépôt qui publie ces archives n’indique aucune licence. Faute d’autorisation claire de redistribution, il n’est pas redistribué ici.

L’installeur l’obtient de deux façons :

- `--export-core-archive /chemin/presenton-export-core-opensource-1.1.2.tgz` : tu fournis le fichier ;
- `--allow-export-download` : l’installeur le télécharge une seule fois pendant l’installation.

## Ce que l’installation télécharge

- paquets Debian (dépôts Debian) ;
- Node.js 22 (NodeSource) si Node 22 ou plus n’est pas déjà installé ;
- `uv` (astral.sh) s’il n’est pas déjà installé ;
- bibliothèques Python (PyPI) et Node (registre npm) ;
- modèle spaCy `en_core_web_sm` (releases GitHub du projet spaCy) ;
- éventuellement les modèles d’embeddings FastEmbed (Hugging Face), si le cache fourni ne suffit pas ;
- le module d’export, seulement avec `--allow-export-download`.

Une fois installé, Presenton ne contacte que les services que tu configures : Ollama et ComfyUI sur ton réseau local.
