# syntax=docker/dockerfile:1
# Suit les branches node 22 / PHP 8.4 / FrankenPHP 1 : le déploiement reconstruit
# l'image chaque nuit avec --pull pour récupérer les correctifs de sécurité.
#
# FrankenPHP (PHP 8.4 + Caddy dans un seul binaire), mode classique (pas de mode worker,
# qui garde le noyau Symfony en mémoire entre les requêtes). Le conteneur tourne en
# www-data sur le port 8080 : aucun droit root nécessaire (Pod Security « restricted »).

FROM node:22-alpine AS assets

WORKDIR /app

COPY package.json package-lock.json webpack.config.js postcss.config.js tailwind.config.js ./
RUN npm ci

COPY assets ./assets
COPY templates ./templates
RUN npm run build

FROM dunglas/frankenphp:1-php8.4-alpine AS base

WORKDIR /app

RUN install-php-extensions @composer intl opcache pdo_mysql \
    && mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
    && echo 'expose_php = Off' > "$PHP_INI_DIR/conf.d/zz-hardening.ini"

# Caddyfile de l'image de base : SERVER_NAME sans nom d'hôte = pas de HTTPS automatique
# (le TLS est fait par Cloudflare), public/ comme racine via php_server. API d'admin Caddy coupée.
ENV APP_ENV=prod \
    APP_DEBUG=0 \
    SERVER_NAME=:8080 \
    CADDY_GLOBAL_OPTIONS="admin off"

FROM base AS vendor

COPY composer.json composer.lock symfony.lock ./
RUN composer install --no-dev --no-scripts --no-autoloader --prefer-dist --no-progress --no-interaction

COPY . .
# .env de l'image : uniquement APP_ENV (voir docker/env.prod)
COPY docker/env.prod .env
RUN composer dump-autoload --classmap-authoritative --no-dev --no-interaction

FROM base AS runtime

COPY --from=vendor /app ./
COPY --from=assets /app/public/build ./public/build
COPY docker/entrypoint.sh /usr/local/bin/pomodoro-entrypoint

# - var/ : cache et journaux de Symfony ; /data et /config : état de Caddy
# - l'image de base pose cap_net_bind_service sur frankenphp (pour écouter sur :80) ;
#   inutile sur :8080, et cette capacité de fichier empêche le binaire de démarrer
#   quand le pod interdit l'élévation de privilèges (allowPrivilegeEscalation: false)
RUN mkdir -p var/cache var/log config/jwt /data/caddy /config/caddy \
    && chown -R www-data:www-data var /data /config \
    && chmod +x /usr/local/bin/pomodoro-entrypoint \
    && (setcap -r /usr/local/bin/frankenphp || true)

USER www-data

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD wget -qO /dev/null http://127.0.0.1:8080/ || exit 1

ENTRYPOINT ["pomodoro-entrypoint"]
CMD ["frankenphp", "run", "--config", "/etc/frankenphp/Caddyfile"]
