#!/usr/bin/env bash
set -euo pipefail

if [ $UID != 0 ]; then
    echo This must be run as root.
    exit 1
fi

if ! [ -x "$(command -v docker)" ]; then
    echo "### docker is not installed, installing it now..."
    apt-get update
    apt-get install -y \
        apt-transport-https \
        ca-certificates \
        curl \
        gnupg-agent \
        software-properties-common
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | apt-key add -
    add-apt-repository \
       "deb [arch=amd64] https://download.docker.com/linux/ubuntu \
       $(lsb_release -cs) \
       stable"
    apt-get update
    apt-get install -y docker-ce docker-ce-cli containerd.io
fi

if ! [ -x "$(command -v docker-compose)" ]; then
    echo "### docker-compose is not installed, installing it now..."
    curl -L "https://github.com/docker/compose/releases/download/1.23.2/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
    chmod +x /usr/local/bin/docker-compose
fi

if [ -f .env ]; then
    read -p "### WARNING: Your environment appears to already be set up. Set it up again? [y/N] " -i n -n 1 -r
    echo
    [[ ! $REPLY =~ ^[Yy]$ ]] && exit 1;

    docker-compose stop
    sed -i '/API_PASSWORD=/d' .env

    source .env

    TRUSTED_PROXIES_PREVIOUS="${TRUSTED_PROXIES:-}"
fi

if lsof -Pi -sTCP:LISTEN | grep -P ':80[^0-9]' >/dev/null ; then
    read -p "Port 80 is currently in use. Do you wish to continue anyway? [y/N] " -i n -n 1 -r
    echo
    [[ ! $REPLY =~ ^[Yy]$ ]] && exit 1;
fi

APP_KEY="base64:$(head -c32 /dev/urandom | base64)";
read -ep "Enter your portal domain name (such as portal.example.com): " -i "${NGINX_HOST:-}" NGINX_HOST
read -ep "Enter Your API Username: " -i "${API_USERNAME:-}" API_USERNAME
read -esp "Enter Your API Password (output will not be displayed): " API_PASSWORD
echo
read -ep "Enter Your Instance URL (e.g. https://example.sonar.software): " -i "${SONAR_URL:-}" SONAR_URL

# The portal serves plain HTTP on port 80 and is always reached through a TLS-terminating
# reverse proxy, so forwarded headers are trusted only from the proxies listed here.
TRUSTED_PROXIES_ENABLED=true
echo "The portal listens on HTTP port 80 only. Your TLS proxy must forward the original Host header"
echo "and set X-Forwarded-For and X-Forwarded-Proto."
echo "Enter the addresses or CIDR ranges the proxy connects to the portal from, comma-separated."
echo "If the proxy runs on this host, that is usually the Docker bridge network, e.g. 172.16.0.0/12."
echo "Use * only if nothing but the proxy can reach port 80 on this server."
TRUSTED_PROXIES=""
until [ -n "$TRUSTED_PROXIES" ]; do
    read -ep "Trusted proxies: " -i "${TRUSTED_PROXIES_PREVIOUS:-}" TRUSTED_PROXIES
    # .env is sourced on the next run, where an unquoted space would end the value.
    TRUSTED_PROXIES="${TRUSTED_PROXIES//[[:space:]]/}"
done
read -ep "Address to publish port 80 on (e.g. 127.0.0.1:80 if the proxy is on this host, or 80 for all interfaces): " -i "${PORTAL_HTTP_BIND:-80}" PORTAL_HTTP_BIND

TRIMMED_SONAR_URL=$(echo "$SONAR_URL" | sed 's:/*$::')

cat << EOF > ".env"
APP_KEY=$APP_KEY
NGINX_HOST=$NGINX_HOST
API_USERNAME=$API_USERNAME
API_PASSWORD=$API_PASSWORD
SONAR_URL=$TRIMMED_SONAR_URL
TRUSTED_PROXIES_ENABLED=$TRUSTED_PROXIES_ENABLED
TRUSTED_PROXIES=$TRUSTED_PROXIES
PORTAL_HTTP_BIND=$PORTAL_HTTP_BIND
EOF

export APP_KEY
export NGINX_HOST
export API_USERNAME
export API_PASSWORD
export SONAR_URL

docker pull sonarsoftware/customerportal:stable

docker-compose up -d

until [ "`docker inspect -f {{.State.Running}} sonar-customerportal`"=="true" ]; do
    sleep 0.1;
done;

echo "### The app key is: $APP_KEY";
echo "### Back this up somewhere in case you need it."
docker exec sonar-customerportal sh -c "/etc/my_init.d/99_init_laravel.sh && cd /var/www/html && setuser www-data php artisan sonar:settingskey"
echo "### Point your TLS proxy at http://<this server>:80 for $NGINX_HOST."
echo "### Then navigate to https://$NGINX_HOST/settings and use the above settings key configure your portal."
