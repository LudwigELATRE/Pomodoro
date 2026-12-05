#!/bin/sh
# Déploie la version actuelle du dépôt dans k3s :
#   1. construit l'image (avec --pull, pour récupérer les correctifs des images de base)
#   2. l'importe dans le containerd de k3s, sous un tag égal au commit
#   3. applique les manifestes et attend que la nouvelle version réponde
# Usage sur le VPS : deploy/k3s/deployer.sh   (les secrets doivent exister : secrets.sh)
set -eu
cd "$(dirname "$0")/../.."

k() { sudo k3s kubectl "$@"; }

TAG="k3s-$(git rev-parse --short=12 HEAD)-$(date +%Y%m%d%H%M)"
IMAGE="pomodoro-php:$TAG"

docker build --pull -t "$IMAGE" .
docker save "$IMAGE" | sudo k3s ctr -n k8s.io images import - >/dev/null
docker rmi "$IMAGE" >/dev/null

k apply -f deploy/k3s/00-namespace.yaml
k apply -f deploy/k3s/10-reseau.yaml -f deploy/k3s/20-database.yaml
# L'image du manifeste est un repère, remplacé par le vrai tag avant l'application
sed "s|pomodoro-php:a-remplacer|docker.io/library/$IMAGE|" deploy/k3s/30-app.yaml | k apply -f -

k -n pomodoro rollout status statefulset/database --timeout=5m
if ! k -n pomodoro rollout status deployment/pomodoro --timeout=5m; then
  k -n pomodoro logs deployment/pomodoro --tail=50 || true
  exit 1
fi

# Ménage : on garde les 3 dernières images Pomodoro dans k3s (retour arrière possible).
# Le tri se fait sur la date en fin de tag (k3s-<commit>-<AAAAMMJJHHMM>), pas sur le commit,
# et l'image qui vient d'être déployée n'est jamais supprimée.
sudo k3s ctr -n k8s.io images ls -q | grep '^docker.io/library/pomodoro-php:k3s-' |
  grep -vxF "docker.io/library/$IMAGE" | awk -F- '{print $NF, $0}' | sort | cut -d' ' -f2 | head -n -2 |
  xargs -r sudo k3s ctr -n k8s.io images rm >/dev/null

echo "Déployé : $IMAGE"
