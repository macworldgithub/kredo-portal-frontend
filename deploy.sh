#!/usr/bin/env bash
set -Eeuo pipefail

app=kredo-portal
hosts=(partners.kredo.au www.partners.kredo.au)
port=4072
state="/var/lib/$app"
home="$state/home"
releases="$state/releases"
current="$state/current"
webroot="/var/www/$app-acme"
available="/etc/nginx/sites-available/$app.conf"
enabled="/etc/nginx/sites-enabled/$app.conf"
marker="# Managed by kredo-portal deploy.sh"
api_url=${NEXT_PUBLIC_API_URL:-/api}

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[[ $EUID == 0 ]] || fail 'Run deploy.sh as root on the VPS.'
cd -- "$(dirname -- "$(readlink -f -- "$0")")"
exec 9>"/run/lock/$app-deploy.lock"
flock -n 9 || fail 'Another portal deployment is running.'

packages=()
for item in git:git curl:curl nginx:nginx certbot:certbot openssl:openssl xz:xz-utils; do
    command -v "${item%%:*}" >/dev/null || packages+=("${item#*:}")
done
[[ -r /etc/ssl/certs/ca-certificates.crt ]] || packages+=(ca-certificates)
if (( ${#packages[@]} )); then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}"
fi

git diff --quiet HEAD -- || fail 'Commit tracked changes before deploying.'
revision=$(git rev-parse HEAD)
install -d -m 0755 "$state" "$releases" "$webroot/.well-known/acme-challenge"
scratch=$(mktemp -d "/run/$app.XXXXXX")
candidate=
previous=$(readlink -- "$current" || true)
switched=false

as_app() { runuser -u "$app" -- env HOME="$home" PATH="$PATH" "$@" 9>&-; }

activate() {
    ln -sfn -- "$1" "$state/current.next"
    mv -Tf -- "$state/current.next" "$current"
}

start_app() {
    if as_app pm2 describe "$app" >/dev/null 2>&1; then
        as_app env NODE_ENV=production pm2 restart "$app" --update-env
    else
        as_app env NODE_ENV=production pm2 start "$(command -v npm)" --name "$app" \
            --cwd "$current" --interpreter "$(command -v node)" -- \
            start -- --hostname 127.0.0.1 --port "$port"
    fi
}

cleanup() {
    local status=$?
    trap - EXIT
    if [[ $switched == true ]]; then
        printf 'Restoring the previous portal release.\n' >&2
        if [[ -n $previous ]]; then
            activate "$previous"
            start_app || true
            as_app pm2 save || true
        else
            as_app pm2 delete "$app" || true
            rm -f -- "$current"
        fi
    fi
    [[ -z $candidate ]] || rm -rf -- "$candidate"
    rm -rf -- "$scratch"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

export PATH="/opt/$app/node/bin:/opt/$app/pm2/bin:$PATH"
if ! command -v npm >/dev/null || ! node -e '
    const [major, minor] = process.versions.node.split(".").map(Number);
    process.exit(major > 20 || (major === 20 && minor >= 9) ? 0 : 1);
'; then
    case "$(uname -m)" in
        x86_64) arch=x64 ;;
        aarch64) arch=arm64 ;;
        *) fail 'Install Node.js >=20.9 and npm for this architecture.' ;;
    esac
    node_version=v24.23.0
    archive="node-$node_version-linux-$arch.tar.xz"
    origin="https://nodejs.org/dist/$node_version"
    (
        cd "$scratch"
        curl -fsSLO --retry 3 "$origin/SHASUMS256.txt"
        curl -fsSLO --retry 3 "$origin/$archive"
        awk -v name="$archive" '$2 == name {print}' SHASUMS256.txt | sha256sum -c -
        install -d -m 0755 "/opt/$app/node"
        tar -xJf "$archive" --strip-components=1 --no-same-owner -C "/opt/$app/node"
    )
fi
command -v pm2 >/dev/null || npm install -g --prefix "/opt/$app/pm2" pm2@6.0.14

id "$app" >/dev/null 2>&1 || useradd --system --user-group --home-dir "$home" --shell /usr/sbin/nologin "$app"
install -d -m 0750 -o "$app" -g "$app" "$home"
npm_version=$(npm --version)
node_version=$(node --version)
lock_hash=$(git show HEAD:package-lock.json | sha256sum)
dependency_key="$node_version $npm_version $lock_hash"
release_key=$(printf '%s\n' "$revision" "$dependency_key" "$api_url" | sha256sum)
app_healthy() {
    curl -fsS --max-time 3 "http://127.0.0.1:$port/" -o /dev/null 2>/dev/null
}

if [[ $(cat "$current/.release-key" 2>/dev/null || true) != "$release_key" ||
      ! -s "$current/.next/BUILD_ID" || ! -x "$current/node_modules/.bin/next" ]]; then
    candidate=$(mktemp -d "$releases/release.XXXXXX")
    chmod 0755 "$candidate"
    git archive "$revision" | tar -xf - -C "$candidate"
    if [[ $(cat "$current/.dependency-key" 2>/dev/null || true) == "$dependency_key" &&
          -x "$current/node_modules/.bin/next" ]]; then
        printf 'Reusing installed npm dependencies.\n'
        cp -a --reflink=auto "$current/node_modules" "$candidate/node_modules"
    fi
    printf '%s\n' "$dependency_key" > "$candidate/.dependency-key"
    printf '%s\n' "$release_key" > "$candidate/.release-key"
    chown -R "$app:$app" "$candidate"
    (
        cd "$candidate"
        [[ -x node_modules/.bin/next ]] || as_app npm ci --include=dev
        as_app env NEXT_PUBLIC_API_URL="$api_url" NEXT_TELEMETRY_DISABLED=1 npm run build
    )
    # Keep the last successful release until the new process answers.
    switched=true
    activate "$candidate"
    start_app
elif ! app_healthy; then
    start_app
fi

for attempt in {1..30}; do
    app_healthy && break
    sleep 1
done
app_healthy || fail "Next.js failed its health check on port $port."
if [[ $(systemctl is-enabled "pm2-$app" 2>/dev/null || true) != enabled ]]; then
    pm2 startup systemd -u "$app" --hp "$home" 9>&-
fi
as_app pm2 save
if [[ $switched == true ]]; then
    switched=false
    candidate=
    live=$(readlink -- "$current")
    for old in "$releases"/release.*; do
        [[ $old == "$live" || $old == "$previous" ]] || rm -rf -- "$old"
    done
fi

has_cert() {
    local path="/etc/letsencrypt/live/$1"
    [[ -r $path/privkey.pem ]] &&
        openssl verify -verify_hostname "$1" -untrusted "$path/fullchain.pem" "$path/cert.pem" >/dev/null 2>&1
}

proxy_locations() {
    cat <<'NGINX'
    location /api/ {
        proxy_pass https://kredo-backend.omnisuiteai.com;
        proxy_ssl_server_name on;
        proxy_ssl_verify on;
        proxy_ssl_verify_depth 3;
        proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
        proxy_set_header Host $proxy_host;
        # The browser calls this same-origin path. The upstream uses bearer tokens.
        proxy_set_header Origin "";
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }
    location / {
        proxy_pass http://127.0.0.1:4072;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_buffering off;
    }
NGINX
}

render_site() {
    local host
    printf '%s\n' "$marker"
    for host in "${hosts[@]}"; do
        cat <<NGINX
server {
    listen 80;
    listen [::]:80;
    server_name $host;
    location ^~ /.well-known/acme-challenge/ {
        allow all;
        root $webroot;
        try_files \$uri =404;
    }
NGINX
        if has_cert "$host"; then
            printf '    location / { return 301 https://%s$request_uri; }\n' "$host"
        else
            printf '    allow 127.0.0.1;\n    allow ::1;\n    deny all;\n'
            proxy_locations
        fi
        printf '}\n'
        if has_cert "$host"; then
            cat <<NGINX
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name $host;
    ssl_certificate /etc/letsencrypt/live/$host/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$host/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
NGINX
            proxy_locations
            printf '}\n'
        fi
    done
}

apply_site() {
    local had_file=false had_link=false validation
    if [[ -e $available || -L $available ]]; then
        [[ ! -L $available && $(head -n 1 "$available") == "$marker" ]] ||
            fail "Review the existing unmanaged Nginx site at $available."
        had_file=true
    fi
    if [[ -e $enabled || -L $enabled ]]; then
        [[ -L $enabled && $(readlink -f "$enabled") == "$available" ]] ||
            fail "Review the existing unmanaged Nginx site at $enabled."
        had_link=true
    fi

    render_site > "$scratch/site.conf"
    if [[ $had_link == true ]] && cmp -s "$scratch/site.conf" "$available"; then
        return
    fi
    [[ $had_file == false ]] || cp -p -- "$available" "$scratch/previous.conf"
    install -m 0644 "$scratch/site.conf" "$available.tmp"
    mv -Tf -- "$available.tmp" "$available"
    if [[ $had_link == false ]] && ! ln -s -- "$available" "$enabled"; then
        [[ $had_file == true ]] || rm -f -- "$available"
        fail "Could not enable $available."
    fi
    if validation=$(nginx -t 2>&1) &&
        ! grep -Eq 'conflicting server name "(www\.)?partners\.kredo\.au"' <<< "$validation" &&
        systemctl reload nginx; then
        return
    fi
    printf '%s\n' "$validation" >&2
    if [[ $had_file == true ]]; then
        install -m 0644 "$scratch/previous.conf" "$available"
    else
        rm -f -- "$available"
    fi
    [[ $had_link == true ]] || rm -f -- "$enabled"
    fail 'Nginx rejected the portal site configuration.'
}

systemctl enable --now nginx
apply_site
hook=/etc/letsencrypt/renewal-hooks/deploy/50-kredo-portal-nginx
install -d -m 0755 "$(dirname "$hook")"
cat > "$scratch/renew-hook" <<'HOOK'
#!/bin/sh
case "$RENEWED_LINEAGE" in
    /etc/letsencrypt/live/partners.kredo.au|/etc/letsencrypt/live/www.partners.kredo.au)
        nginx -t && systemctl reload nginx
        ;;
esac
HOOK
if ! cmp -s "$scratch/renew-hook" "$hook"; then
    install -m 0755 "$scratch/renew-hook" "$hook"
fi
if systemctl cat certbot.timer >/dev/null 2>&1; then
    systemctl enable --now certbot.timer
elif ! systemctl is-active --quiet snap.certbot.renew.timer; then
    fail 'Enable automated Certbot renewal on this host.'
fi

for host in "${hosts[@]}"; do
    has_cert "$host" && continue
    if ! getent ahosts "$host" >/dev/null; then
        printf 'Pending HTTPS for %s. Point its DNS at this server.\n' "$host" >&2
        continue
    fi
    email_args=(--register-unsafely-without-email)
    [[ -z ${CERTBOT_EMAIL:-} ]] || email_args=(--email "$CERTBOT_EMAIL")
    certbot certonly --webroot --webroot-path "$webroot" --non-interactive --agree-tos \
        --keep-until-expiring "${email_args[@]}" --cert-name "$host" -d "$host" ||
        printf 'Pending HTTPS for %s. See the Certbot output above.\n' "$host" >&2
done
apply_site

verify_host() {
    local hostname=$1 scheme=$2 listen_port=$3
    # Nginx can still serve its previous configuration when reload returns.
    curl -fsS --retry 4 --retry-all-errors --retry-delay 1 --max-time 5 \
        --resolve "$hostname:$listen_port:127.0.0.1" "$scheme://$hostname/" -o /dev/null
}

pending=0
for host in "${hosts[@]}"; do
    if has_cert "$host"; then
        verify_host "$host" https 443
        printf 'HTTPS verified for %s.\n' "$host"
    else
        verify_host "$host" http 80
        printf 'HTTP verified through loopback for %s. Public HTTPS is pending.\n' "$host"
        pending=2
    fi
done
printf 'Portal release %s is running under PM2.\n' "$revision"
exit "$pending"
