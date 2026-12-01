# Pomodoro sur k3s

Pomodoro tourne dans le cluster k3s du VPS, dans son propre namespace `pomodoro`.
C'est le **modèle** pour migrer les autres projets de Docker Compose vers k3s.

## Ce qu'il y a dans le namespace

| Fichier | Contenu |
| --- | --- |
| `00-namespace.yaml` | Namespace, Pod Security (`baseline` imposé, `restricted` signalé), quota et valeurs par défaut des ressources |
| `10-reseau.yaml` | NetworkPolicy : tout refusé, puis tunnel → app :80, app → base :3306, app → HTTPS public, DNS |
| `20-database.yaml` | MariaDB 11.4 (StatefulSet, volume `local-path` de 2 Go), service `database` |
| `30-app.yaml` | Symfony / Apache (Deployment `Recreate`), service sur l'IP fixe `10.43.200.20` |
| `secrets.sh` | Crée les secrets à partir de `.env.local`, `.env.docker` et `config/jwt/*.pem` (hors git) |
| `deployer.sh` | Construit l'image, l'importe dans k3s (tag = commit + date), applique les manifestes, attend que ça réponde |

```
cloudflared-tunnel (hôte) ──80──> pomodoro ──3306──> database
                                     └──443──> internet (connexion Google)
```

Un pod d'un autre namespace ne peut joindre ni l'app ni la base ; l'app ne peut joindre ni les autres
projets, ni le VPS, ni internet hors HTTPS. La base n'a aucune sortie.

## Opérations courantes (sur le VPS, dans `~/pomodoro`)

```bash
deploy/k3s/deployer.sh                                   # déployer le commit actuel
deploy/k3s/secrets.sh && sudo k3s kubectl -n pomodoro rollout restart deployment/pomodoro   # après un changement de .env.local
sudo k3s kubectl -n pomodoro get pods                    # état
sudo k3s kubectl -n pomodoro logs deployment/pomodoro    # journaux (aussi dans Grafana)
sudo k3s kubectl -n pomodoro rollout undo deployment/pomodoro   # revenir à la version précédente (3 images gardées)
```

## Bascule depuis Docker Compose (une seule fois)

Coupure de l'ordre d'une minute. Le déploiement k3s doit déjà tourner (`deployer.sh`).

```bash
cd ~/pomodoro
docker stop pomodoro_php                                  # plus aucune écriture dans l'ancienne base
docker exec pomodoro_db sh -c 'mariadb-dump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction --routines --triggers pomodoro' > /tmp/pomodoro.sql
sudo k3s kubectl -n pomodoro exec -i database-0 -- sh -c 'mariadb -uroot -p"$MYSQL_ROOT_PASSWORD" pomodoro' < /tmp/pomodoro.sql
rm /tmp/pomodoro.sql
```

Puis, dans `~/cloudflared/config.yml` (écriture en place, pas de `sed -i`), règle `pomodoro.elydris.fr` :
`service: http://localhost:8001` devient `service: http://10.43.200.20:80`, et :

```bash
cd ~/cloudflared && docker compose restart               # coupe quelques secondes tous les sites du tunnel
curl -sI https://pomodoro.elydris.fr/ | head -1           # 200 attendu
```

Fusionner ensuite la PR qui fait passer `deploy.yml` sur `deployer.sh`.
Garder l'ancienne base quelques jours (`docker compose stop`, sans `down -v`) pour pouvoir revenir en arrière :
remettre la règle du tunnel sur `localhost:8001` et `docker compose start`.

## Reproduire le modèle pour un autre projet

1. Copier `deploy/k3s/`, remplacer `pomodoro` par le nom du projet partout.
2. Choisir une IP fixe libre dans `10.43.200.x` pour le service exposé au tunnel
   (pris : `.10` à `.12` Stock Péyi, `.20` Pomodoro).
3. Adapter `10-reseau.yaml` aux flux réels du projet : ports de la base, sorties internet nécessaires (SMTP, API…).
4. Ajuster les ressources sur la consommation mesurée (`docker stats`), et le quota du namespace.
5. Tester en parallèle de Docker (service sur l'IP fixe, tunnel inchangé), puis basculer comme ci-dessus.

## Reste à faire

- **Sauvegardes** : Pomodoro n'en a pas (ni avant ni après la migration). Les volumes `local-path`
  sont dans `/var/lib/rancher/k3s/storage/`. Prévoir un `mariadb-dump` quotidien comme pour TTV et elydris-api.
- **Durcissement** : l'image `php:apache` démarre en root (port 80, `su` vers www-data dans l'entrypoint),
  d'où le niveau `baseline` et quelques capacités Linux gardées. Passer Apache sur le port 8080 en
  utilisateur www-data permettrait le niveau `restricted`.
