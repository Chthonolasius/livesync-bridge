# Déploiement `vault-sync` (k3s, namespace `obsidian-sync`)

Déploiement du composant **vault-sync** : un pod à deux conteneurs qui matérialise
le vault Obsidian depuis CouchDB (LiveSync) et le pousse vers GitHub.

- `bridge` — image `ghcr.io/chthonolasius/livesync-bridge` (buildée par la CI de ce
  repo). Lit CouchDB (`obsidiannotes`) et écrit les `.md` dans `/app/data` (volume
  `storage`, partagé avec le sidecar).
- `git-sync` — `alpine/git`, exécute [`git-sync.sh`](./git-sync.sh) en boucle
  (`INTERVAL=300s`). Commit des modifs Obsidian, merge de `main` (humain prime,
  conflit IA → `*_conflit_IA.md`), puis `git push` sur `main`.

## Authentification du push — GitHub App `obsidian-sync-bridge`

Depuis la v2 (2026-06-24), `git-sync` ne pousse **plus** via un PAT mais via la
**GitHub App `obsidian-sync-bridge`** : un *installation token* (TTL 1h) est
régénéré avant chaque cycle et injecté dans l'URL du remote.

Raison (sécurité) : `main` du dépôt `obsidian-sync-repo` est protégé par un ruleset
dont la GitHub App est le **seul bypass actor**. Ainsi seul `vault-sync` peut écrire
`main`, tandis que les PAT des workspaces Claude restent cantonnés à `feat/*`
(invariant « IA → feat/* uniquement »).

## Prérequis (hors de ce repo)

Ressources à créer dans le namespace `obsidian-sync` avant `apply` :

| Ressource | Type | Contenu |
|---|---|---|
| `couch-exporter-secret` | Secret | `COUCH_URL` (URL CouchDB avec credentials) |
| `vault-sync-app-secret` | Secret | `APP_ID`, `INSTALLATION_ID`, `PRIVATE_KEY` (.pem de la GitHub App) |

Création du Secret de la GitHub App (clé jamais commitée) :

```sh
kubectl -n obsidian-sync create secret generic vault-sync-app-secret \
  --from-literal=APP_ID=<app-id> \
  --from-literal=INSTALLATION_ID=<installation-id> \
  --from-file=PRIVATE_KEY=./obsidian-sync-bridge.private-key.pem
```

## Déploiement

```sh
kubectl apply -k deploy/k8s/
# changement de git-sync.sh (nom de ConfigMap figé) -> forcer le rollout :
kubectl -n obsidian-sync rollout restart deploy/vault-sync
```

Les volumes `storage` et `meta` sont des `emptyDir` : au redémarrage, le bridge
re-matérialise le vault depuis CouchDB et `git-sync` re-bootstrappe son `.git`.
