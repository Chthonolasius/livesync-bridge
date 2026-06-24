#!/bin/sh
# git-sync : pont Git <-> work-tree pour le composant vault-sync.
# Le .git vit dans GIT_META (hors du work-tree) pour rester invisible du bridge
# LiveSync qui surveille WORK_TREE. Stratégie de conflit : HUMAIN prime —
# note.md garde la version locale (Obsidian via bridge), la version distante (IA,
# mergée dans BRANCH) est matérialisée en note_conflit_IA.md (jamais d'écrasement).
#
# v2 (2026-06-24) : authentification du push via la GitHub App "obsidian-sync-bridge"
#   au lieu du PAT. Un installation token (TTL 1h) est régénéré AVANT CHAQUE cycle
#   et injecté dans l'URL du remote. Objectif sécurité : seule cette App est bypass
#   actor de la branch protection de `main` ; les PAT des workspaces Claude restent
#   cantonnés à feat/*. (cf. Roadmap "Branch protection main — GitHub App vault-sync")
#
# Secret monté en lecture seule sur GH_APP_DIR (vault-sync-app-secret) :
#   APP_ID, INSTALLATION_ID, PRIVATE_KEY (.pem PKCS#1).
#
# Env requis : WORK_TREE, GIT_META, REPO_URL, BRANCH (def main)
#              GIT_NAME, GIT_EMAIL  (identité des commits)
# Optionnel  : LOOP=1 + INTERVAL=<s> pour boucler (sidecar), sinon un seul cycle.
#              GH_APP_DIR (def /etc/gh-app), GH_API (def https://api.github.com)
set -eu

: "${WORK_TREE:?}"
: "${GIT_META:?}"
: "${REPO_URL:?}"
BRANCH="${BRANCH:-main}"
GIT_NAME="${GIT_NAME:-Obsidian Bridge Bot}"
GIT_EMAIL="${GIT_EMAIL:-bridge@bot}"
GH_APP_DIR="${GH_APP_DIR:-/etc/gh-app}"
GH_API="${GH_API:-https://api.github.com}"

G="git --git-dir=${GIT_META}/.git --work-tree=${WORK_TREE}"

log() { echo "[git-sync] $*"; }

# base64url sans padding (encodage des segments du JWT).
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# mint_token : génère un installation token GitHub App (TTL 1h).
# Imprime le token sur stdout, ou rien si échec.
mint_token() {
  _appid=$(cat "${GH_APP_DIR}/APP_ID")
  _inst=$(cat "${GH_APP_DIR}/INSTALLATION_ID")
  _pem="${GH_APP_DIR}/PRIVATE_KEY"
  _now=$(date +%s); _iat=$((_now - 60)); _exp=$((_now + 540))
  _hdr=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
  _pl=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "$_iat" "$_exp" "$_appid" | b64url)
  _sig=$(printf '%s.%s' "$_hdr" "$_pl" | openssl dgst -sha256 -sign "$_pem" | b64url)
  _jwt="${_hdr}.${_pl}.${_sig}"
  # parsing tolérant à l'espace : GitHub renvoie du JSON indenté ("token": "ghs_...").
  curl -s -X POST \
    -H "Authorization: Bearer ${_jwt}" \
    -H "Accept: application/vnd.github+json" \
    "${GH_API}/app/installations/${_inst}/access_tokens" \
    | grep -o '"token": *"[^"]*"' | head -1 | cut -d'"' -f4
}

# refresh_remote : régénère un token App et réécrit l'URL du remote origin
# (le token vit dans .git/config sur le volume meta, expire en 1h, réécrit chaque cycle).
refresh_remote() {
  _tok=$(mint_token || true)
  if [ -z "${_tok:-}" ]; then
    log "ERREUR: installation token (GitHub App) vide — refresh impossible"
    return 1
  fi
  _url=$(printf '%s' "${REPO_URL}" | sed -e "s#^https://#https://x-access-token:${_tok}@#")
  if $G remote get-url origin >/dev/null 2>&1; then
    $G remote set-url origin "${_url}"
  else
    $G remote add origin "${_url}"
  fi
}

bootstrap() {
  [ -d "${GIT_META}/.git" ] && return 0
  log "bootstrap: init git-dir séparé sur ${BRANCH}"
  mkdir -p "${GIT_META}"
  $G init -q -b "${BRANCH}"
  $G config user.name "${GIT_NAME}"
  $G config user.email "${GIT_EMAIL}"
  $G config --add safe.directory "${WORK_TREE}"
  refresh_remote
  $G fetch -q origin "${BRANCH}"
  # index = état de BRANCH ; le work-tree garde son contenu (rempli par le bridge
  # depuis CouchDB) -> le 1er sync_once committera les éventuels écarts.
  $G reset --mixed -q "origin/${BRANCH}"
}

sync_once() {
  # 0. Token App frais (TTL 1h) avant tout accès distant (fetch + push).
  refresh_remote

  # 1. Capturer les modifs locales (Obsidian -> bridge -> fichiers).
  $G add -A
  if ! $G diff --cached --quiet; then
    $G commit -q -m "obsidian: $(date -u +%FT%TZ)"
    log "commit local des modifs Obsidian"
  fi

  # 2. Récupérer BRANCH (merges IA validés) et merger, HUMAIN prime.
  $G fetch -q origin "${BRANCH}"
  if $G merge --no-commit --no-ff "origin/${BRANCH}" >/dev/null 2>&1; then
    : # pas de conflit (fast-forward logique ou auto-merge ou déjà à jour)
  else
    log "conflit(s) -> matérialisation note_conflit_IA.md (humain prime)"
    $G diff --name-only --diff-filter=U | while IFS= read -r f; do
      case "$f" in
        *.md) target="${f%.md}_conflit_IA.md" ;;
        *)    target="${f}_conflit_IA" ;;
      esac
      $G show "origin/${BRANCH}:${f}" > "${WORK_TREE}/${target}" 2>/dev/null || true
      $G checkout --ours -- "$f" 2>/dev/null || true
      $G add "$f" "$target" 2>/dev/null || true
      log "  conflit: $f -> garde local, IA dans $target"
    done
  fi

  # 3. Finaliser le merge commit s'il y a lieu.
  if [ -f "${GIT_META}/.git/MERGE_HEAD" ]; then
    $G commit -q --no-edit
  fi

  # 4. Pousser la branche.
  $G push -q origin "HEAD:${BRANCH}"
  log "push OK -> ${BRANCH}"
}

# wait_stable : n'autorise le 1er commit qu'une fois le sync initial du bridge
# terminé (storage stable), sinon on pousserait un main amputé.
wait_stable() {
  log "attente fin du sync initial du bridge (storage stable)..."
  prev=-1
  while :; do
    cur=$(find "${WORK_TREE}" -type f 2>/dev/null | wc -l)
    if [ "$cur" -gt 0 ] && [ "$cur" = "$prev" ]; then
      log "storage stable: ${cur} fichiers"
      return 0
    fi
    log "  ...${cur} fichiers"
    prev="$cur"
    sleep "${STABLE_INTERVAL:-30}"
  done
}

FRESH=0
[ -d "${GIT_META}/.git" ] || FRESH=1
bootstrap
[ "$FRESH" = "1" ] && wait_stable

if [ "${LOOP:-0}" = "1" ]; then
  while true; do
    sync_once || log "ERREUR sync (on retentera)"
    sleep "${INTERVAL:-300}"
  done
else
  sync_once
fi
