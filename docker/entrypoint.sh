#!/bin/sh
# Lancé en www-data : migrations Doctrine puis préchauffage du cache, avant FrankenPHP.
# Les clés JWT sont montées dans config/jwt (secret k3s, ou dossier local avec Docker Compose).
set -e

mkdir -p var/cache var/log

if [ "${RUN_MIGRATIONS:-1}" = "1" ]; then
    php bin/console doctrine:migrations:migrate --no-interaction --allow-no-migration
fi
php bin/console cache:warmup

exec "$@"
