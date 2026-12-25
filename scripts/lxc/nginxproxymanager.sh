#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: tteck (tteckster) | Co-Author: CrazyWolf13, MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://nginxproxymanager.com/ | Github: https://github.com/NginxProxyManager/nginx-proxy-manager

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Nginx Proxy Manager"
var_tags="${var_tags:-webservers-proxies}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-12}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y \
    apache2-utils \
    logrotate \
    build-essential \
    libpcre3-dev \
    libssl-dev \
    zlib1g-dev \
    git \
    python3 \
    python3-dev \
    python3-pip \
    python3-venv \
    python3-cffi
  msg_ok "Installed Dependencies"

  msg_info "Setting up Certbot"
  $STD python3 -m venv /opt/certbot
  $STD /opt/certbot/bin/pip install --upgrade pip setuptools wheel
  $STD /opt/certbot/bin/pip install certbot certbot-dns-cloudflare
  ln -sf /opt/certbot/bin/certbot /usr/local/bin/certbot
  msg_ok "Set up Certbot"

  fetch_and_deploy_gh_release "openresty" "openresty/openresty" "prebuild" "latest" "/opt/openresty" "openresty-*.tar.gz"

  msg_info "Building OpenResty"
  cd /opt/openresty || exit
  $STD ./configure \
    --with-http_v2_module \
    --with-http_realip_module \
    --with-http_stub_status_module \
    --with-http_ssl_module \
    --with-http_sub_module \
    --with-http_auth_request_module \
    --with-pcre-jit \
    --with-stream \
    --with-stream_ssl_module
  $STD make -j"$(nproc)"
  $STD make install
  rm -rf /opt/openresty

  cat << 'EOF' > /lib/systemd/system/openresty.service
[Unit]
Description=The OpenResty Application Platform
After=syslog.target network-online.target remote-fs.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/bin/mkdir -p /tmp/nginx/body /run/nginx
ExecStartPre=/usr/local/openresty/nginx/sbin/nginx -t
ExecStart=/usr/local/openresty/nginx/sbin/nginx -g 'daemon off;'

[Install]
WantedBy=multi-user.target
EOF
  msg_ok "Built OpenResty"

  NODE_VERSION="22" NODE_MODULE="yarn" setup_nodejs
  RELEASE=$(get_latest_github_release "NginxProxyManager/nginx-proxy-manager")
  fetch_and_deploy_gh_release "nginxproxymanager" "NginxProxyManager/nginx-proxy-manager" "tarball" "v${RELEASE}"

  msg_info "Setting up Environment"
  ln -sf /usr/bin/python3 /usr/bin/python
  ln -sf /usr/local/openresty/nginx/sbin/nginx /usr/sbin/nginx
  ln -sf /usr/local/openresty/nginx/ /etc/nginx
  sed -i "0,/\"version\": \"[^\"]*\"/s|\"version\": \"[^\"]*\"|\"version\": \"$RELEASE\"|" /opt/nginxproxymanager/backend/package.json
  sed -i "0,/\"version\": \"[^\"]*\"/s|\"version\": \"[^\"]*\"|\"version\": \"$RELEASE\"|" /opt/nginxproxymanager/frontend/package.json
  sed -i 's+^daemon+#daemon+g' /opt/nginxproxymanager/docker/rootfs/etc/nginx/nginx.conf
  NGINX_CONFS=$(find /opt/nginxproxymanager -type f -name "*.conf")
  for NGINX_CONF in $NGINX_CONFS; do
    sed -i 's+include conf.d+include /etc/nginx/conf.d+g' "$NGINX_CONF"
  done

  mkdir -p /var/www/html /etc/nginx/logs
  cp -r /opt/nginxproxymanager/docker/rootfs/var/www/html/* /var/www/html/
  cp -r /opt/nginxproxymanager/docker/rootfs/etc/nginx/* /etc/nginx/
  cp /opt/nginxproxymanager/docker/rootfs/etc/letsencrypt.ini /etc/letsencrypt.ini
  cp /opt/nginxproxymanager/docker/rootfs/etc/logrotate.d/nginx-proxy-manager /etc/logrotate.d/nginx-proxy-manager
  ln -sf /etc/nginx/nginx.conf /etc/nginx/conf/nginx.conf
  rm -f /etc/nginx/conf.d/dev.conf

  mkdir -p /tmp/nginx/body \
    /run/nginx \
    /data/nginx \
    /data/custom_ssl \
    /data/logs \
    /data/access \
    /data/nginx/default_host \
    /data/nginx/default_www \
    /data/nginx/proxy_host \
    /data/nginx/redirection_host \
    /data/nginx/stream \
    /data/nginx/dead_host \
    /data/nginx/temp \
    /var/lib/nginx/cache/public \
    /var/lib/nginx/cache/private \
    /var/cache/nginx/proxy_temp

  chmod -R 777 /var/cache/nginx
  chown root /tmp/nginx

  echo resolver "$(awk 'BEGIN{ORS=" "} $1=="nameserver" {print ($2 ~ ":")? "["$2"]": $2}' /etc/resolv.conf);" > /etc/nginx/conf.d/include/resolvers.conf

  if [ ! -f /data/nginx/dummycert.pem ] || [ ! -f /data/nginx/dummykey.pem ]; then
    $STD openssl req -new -newkey rsa:2048 -days 3650 -nodes -x509 -subj "/O=Nginx Proxy Manager/OU=Dummy Certificate/CN=localhost" -keyout /data/nginx/dummykey.pem -out /data/nginx/dummycert.pem
  fi

  mkdir -p /app/frontend/images
  cp -r /opt/nginxproxymanager/backend/* /app
  msg_ok "Set up Environment"

  msg_info "Building Frontend"
  export NODE_OPTIONS="--max_old_space_size=2048 --openssl-legacy-provider"
  cd /opt/nginxproxymanager/frontend || exit
  sed -E -i 's/"node-sass" *: *"([^"]*)"/"sass": "\1"/g' package.json
  $STD yarn install --network-timeout 600000
  $STD yarn locale-compile
  $STD yarn build
  cp -r /opt/nginxproxymanager/frontend/dist/* /app/frontend
  cp -r /opt/nginxproxymanager/frontend/public/images/* /app/frontend/images
  msg_ok "Built Frontend"

  msg_info "Initializing Backend"
  rm -rf /app/config/default.json
  if [ ! -f /app/config/production.json ]; then
    cat << 'EOF' > /app/config/production.json
{
  "database": {
    "engine": "knex-native",
    "knex": {
      "client": "better-sqlite3",
      "connection": {
        "filename": "/data/database.sqlite"
      },
      "useNullAsDefault": true
    }
  }
}
EOF
  fi
  cd /app || exit
  $STD yarn install --network-timeout 600000
  msg_ok "Initialized Backend"

  msg_info "Creating Service"
  CERTBOT_VER=$(/opt/certbot/bin/certbot --version 2>&1 | awk '{print $NF}')
  cat << EOF > /lib/systemd/system/npm.service
[Unit]
Description=Nginx Proxy Manager
After=network.target
Wants=openresty.service

[Service]
Type=simple
Environment=NODE_ENV=production
Environment=CERTBOT_VERSION=${CERTBOT_VER}
ExecStartPre=-mkdir -p /tmp/nginx/body /data/letsencrypt-acme-challenge
ExecStart=/usr/bin/node index.js --abort_on_uncaught_exception --max_old_space_size=250
WorkingDirectory=/app
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
  msg_ok "Created Service"

  msg_info "Starting Services"
  sed -i 's/user npm/user root/g; s/^pid/#pid/g' /usr/local/openresty/nginx/conf/nginx.conf
  sed -r -i 's/^([[:space:]]*)su npm npm/\1#su npm npm/g;' /etc/logrotate.d/nginx-proxy-manager
  systemctl enable -q --now openresty
  systemctl enable -q --now npm
  msg_ok "Started Services"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}:81${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -f /lib/systemd/system/npm.service ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if command -v node &> /dev/null; then
    CURRENT_NODE_VERSION=$(node --version | cut -d'v' -f2 | cut -d'.' -f1)
    if [[ "$CURRENT_NODE_VERSION" != "22" ]]; then
      # OpenResty does not use Node.js, so the proxy keeps running.
      $STD apt purge -y nodejs npm
      $STD apt autoremove -y
      rm -rf /usr/local/bin/node /usr/local/bin/npm
      rm -rf /usr/local/lib/node_modules
      rm -rf ~/.npm
      rm -rf /root/.npm
    fi
  fi

  NODE_VERSION="22" NODE_MODULE="yarn" setup_nodejs

  if dpkg -s openresty &> /dev/null 2>&1; then
    msg_info "Migrating from packaged OpenResty to source"
    rm -f /etc/apt/trusted.gpg.d/openresty-archive-keyring.gpg /etc/apt/trusted.gpg.d/openresty.gpg
    rm -f /etc/apt/sources.list.d/openresty.list /etc/apt/sources.list.d/openresty.sources
    $STD apt purge -y openresty
    $STD apt autoremove -y
    rm -f ~/.openresty
    msg_ok "Migrated from packaged OpenResty to source"
  fi

  local pcre_pkg="libpcre3-dev"
  if grep -qE 'VERSION_ID="1[3-9]"' /etc/os-release 2> /dev/null; then
    pcre_pkg="libpcre2-dev"
  fi
  $STD apt install -y build-essential "$pcre_pkg" libssl-dev zlib1g-dev

  if check_for_gh_release "openresty" "openresty/openresty"; then
    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "openresty" "openresty/openresty" "prebuild" "${CHECK_UPDATE_RELEASE}" "/opt/openresty" "openresty-*.tar.gz"

    msg_info "Building OpenResty"
    cd /opt/openresty || exit
    $STD ./configure \
      --with-http_v2_module \
      --with-http_realip_module \
      --with-http_stub_status_module \
      --with-http_ssl_module \
      --with-http_sub_module \
      --with-http_auth_request_module \
      --with-pcre-jit \
      --with-stream \
      --with-stream_ssl_module
    $STD make -j"$(nproc)"
    $STD make install
    rm -rf /opt/openresty
    cat << 'EOF' > /lib/systemd/system/openresty.service
[Unit]
Description=The OpenResty Application Platform
After=syslog.target network-online.target remote-fs.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/bin/mkdir -p /tmp/nginx/body /run/nginx
ExecStartPre=/usr/local/openresty/nginx/sbin/nginx -t
ExecStart=/usr/local/openresty/nginx/sbin/nginx -g 'daemon off;'

[Install]
WantedBy=multi-user.target
EOF
    if [ -f /opt/nginxproxymanager/docker/rootfs/etc/nginx/nginx.conf ]; then
      cp /opt/nginxproxymanager/docker/rootfs/etc/nginx/nginx.conf /usr/local/openresty/nginx/conf/nginx.conf
      sed -i 's+^daemon+#daemon+g' /usr/local/openresty/nginx/conf/nginx.conf
      sed -i 's+include conf.d+include /etc/nginx/conf.d+g' /usr/local/openresty/nginx/conf/nginx.conf
    fi
    sed -i 's/user npm/user root/g; s/^pid/#pid/g' /usr/local/openresty/nginx/conf/nginx.conf
    systemctl daemon-reload
    systemctl unmask openresty 2> /dev/null || true
    systemctl restart openresty
    msg_ok "Built OpenResty"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi

  cd /root || exit
  if [ -d /opt/certbot ]; then
    msg_info "Updating Certbot"
    $STD /opt/certbot/bin/pip install --upgrade pip setuptools wheel
    $STD /opt/certbot/bin/pip install --upgrade certbot certbot-dns-cloudflare
    msg_ok "Updated Certbot"
  fi

  if check_for_gh_release "nginxproxymanager" "NginxProxyManager/nginx-proxy-manager"; then
    msg_info "Stopping Services"
    systemctl stop openresty
    systemctl stop npm
    msg_ok "Stopped Services"

    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "nginxproxymanager" "NginxProxyManager/nginx-proxy-manager" "tarball" "${CHECK_UPDATE_RELEASE}" "/opt/nginxproxymanager"

    msg_info "Cleaning old files"
    $STD rm -rf /app \
      /var/www/html \
      /etc/nginx \
      /var/log/nginx \
      /var/lib/nginx \
      /var/cache/nginx
    msg_ok "Cleaned old files"

    local RELEASE="${CHECK_UPDATE_RELEASE#v}"
    msg_info "Setting up Environment"
    ln -sf /usr/bin/python3 /usr/bin/python
    ln -sf /usr/local/openresty/nginx/sbin/nginx /usr/sbin/nginx
    ln -sf /usr/local/openresty/nginx/ /etc/nginx
    sed -i "0,/\"version\": \"[^\"]*\"/s|\"version\": \"[^\"]*\"|\"version\": \"$RELEASE\"|" /opt/nginxproxymanager/backend/package.json
    sed -i "0,/\"version\": \"[^\"]*\"/s|\"version\": \"[^\"]*\"|\"version\": \"$RELEASE\"|" /opt/nginxproxymanager/frontend/package.json
    sed -i 's+^daemon+#daemon+g' /opt/nginxproxymanager/docker/rootfs/etc/nginx/nginx.conf
    NGINX_CONFS=$(find /opt/nginxproxymanager -type f -name "*.conf")
    for NGINX_CONF in $NGINX_CONFS; do
      sed -i 's+include conf.d+include /etc/nginx/conf.d+g' "$NGINX_CONF"
    done

    mkdir -p /var/www/html /etc/nginx/logs
    cp -r /opt/nginxproxymanager/docker/rootfs/var/www/html/* /var/www/html/
    cp -r /opt/nginxproxymanager/docker/rootfs/etc/nginx/* /etc/nginx/
    cp /opt/nginxproxymanager/docker/rootfs/etc/letsencrypt.ini /etc/letsencrypt.ini
    cp /opt/nginxproxymanager/docker/rootfs/etc/logrotate.d/nginx-proxy-manager /etc/logrotate.d/nginx-proxy-manager
    ln -sf /etc/nginx/nginx.conf /etc/nginx/conf/nginx.conf
    rm -f /etc/nginx/conf.d/dev.conf

    mkdir -p /tmp/nginx/body \
      /run/nginx \
      /data/nginx \
      /data/custom_ssl \
      /data/logs \
      /data/access \
      /data/nginx/default_host \
      /data/nginx/default_www \
      /data/nginx/proxy_host \
      /data/nginx/redirection_host \
      /data/nginx/stream \
      /data/nginx/dead_host \
      /data/nginx/temp \
      /var/lib/nginx/cache/public \
      /var/lib/nginx/cache/private \
      /var/cache/nginx/proxy_temp

    chmod -R 777 /var/cache/nginx
    chown root /tmp/nginx

    echo resolver "$(awk 'BEGIN{ORS=" "} $1=="nameserver" {print ($2 ~ ":")? "["$2"]": $2}' /etc/resolv.conf);" > /etc/nginx/conf.d/include/resolvers.conf

    if [ ! -f /data/nginx/dummycert.pem ] || [ ! -f /data/nginx/dummykey.pem ]; then
      $STD openssl req -new -newkey rsa:2048 -days 3650 -nodes -x509 -subj "/O=Nginx Proxy Manager/OU=Dummy Certificate/CN=localhost" -keyout /data/nginx/dummykey.pem -out /data/nginx/dummycert.pem
    fi

    mkdir -p /app/frontend/images
    cp -r /opt/nginxproxymanager/backend/* /app
    msg_ok "Set up Environment"

    msg_info "Building Frontend"
    export NODE_OPTIONS="--max_old_space_size=2048 --openssl-legacy-provider"
    cd /opt/nginxproxymanager/frontend || exit
    sed -E -i 's/"node-sass" *: *"([^"]*)"/"sass": "\1"/g' package.json
    $STD yarn install --network-timeout 600000
    $STD yarn locale-compile
    $STD yarn build
    cp -r /opt/nginxproxymanager/frontend/dist/* /app/frontend
    cp -r /opt/nginxproxymanager/frontend/public/images/* /app/frontend/images
    msg_ok "Built Frontend"

    msg_info "Initializing Backend"
    rm -rf /app/config/default.json
    if [ ! -f /app/config/production.json ]; then
      cat << 'EOF' > /app/config/production.json
{
  "database": {
    "engine": "knex-native",
    "knex": {
      "client": "better-sqlite3",
      "connection": {
        "filename": "/data/database.sqlite"
      },
      "useNullAsDefault": true
    }
  }
}
EOF
    fi
    sed -i 's/"client": "sqlite3"/"client": "better-sqlite3"/' /app/config/production.json
    cd /app || exit
    $STD yarn install --network-timeout 600000
    msg_ok "Initialized Backend"

    msg_info "Starting Services"
    CERTBOT_VER=$(/opt/certbot/bin/certbot --version 2>&1 | awk '{print $NF}')
    if grep -q "Environment=CERTBOT_VERSION" /lib/systemd/system/npm.service; then
      sed -i "s|Environment=CERTBOT_VERSION=.*|Environment=CERTBOT_VERSION=${CERTBOT_VER}|" /lib/systemd/system/npm.service
    else
      sed -i "/Environment=NODE_ENV=production/a Environment=CERTBOT_VERSION=${CERTBOT_VER}" /lib/systemd/system/npm.service
    fi
    sed -i 's/user npm/user root/g; s/^pid/#pid/g' /usr/local/openresty/nginx/conf/nginx.conf
    sed -r -i 's/^([[:space:]]*)su npm npm/\1#su npm npm/g;' /etc/logrotate.d/nginx-proxy-manager
    systemctl daemon-reload
    systemctl enable -q --now openresty
    systemctl enable -q --now npm
    msg_ok "Started Services"
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "nginxproxymanager" -- "$@"
