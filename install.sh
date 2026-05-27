#!/bin/bash
set -Eeuo pipefail

trap 'echo -e "\e[1;91mFehler in Zeile $LINENO. Installation abgebrochen.\e[0m"; exit 1' ERR

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
TIMESTAMP="$(date "+%Y.%m.%d-%H.%M")"
VER="V1.0"

print_cmsg() {
  if [[ "${1:-}" == "-n" ]]; then
    shift
    echo -ne "\e[1m$*\e[0m"
  else
    echo -e "\e[1m$*\e[0m"
  fi
}

print_err() {
  echo -e "\e[1;91m$*\e[0m" >&2
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    print_err "Fehler: Befehl '$1' wurde nicht gefunden."
    exit 1
  fi
}

load_env_file() {
  if [[ ! -f "$ENV_FILE" ]]; then
    print_err ".env-Datei wurde unter $ENV_FILE nicht gefunden. Beende Skript."
    exit 1
  fi

  # Eigener Parser statt 'source', damit Passwoerter mit > auch ohne Quotes funktionieren.
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" != *"="* ]] && continue

    key="${line%%=*}"
    value="${line#*=}"

    key="$(echo "$key" | xargs)"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"

    if [[ "$value" == \"*\" && "$value" == *\" ]]; then
      value="${value:1:${#value}-2}"
    elif [[ "$value" == \'*\' && "$value" == *\' ]]; then
      value="${value:1:${#value}-2}"
    fi

    if [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      export "$key=$value"
    fi
  done < "$ENV_FILE"

  print_cmsg ".env-Datei gefunden und geladen."
}

require_env_vars() {
  local missing=0
  local vars=(
    INSTALL_DIR
    LOG_DIR
    BACKUP_DIR
    MYSQL_ROOT_PASSWORD
    MYSQL_DATABASE
    MYSQL_ROOT_USER
    MYSQL_USER
    MYSQL_PASSWORD
    CONTAINER_MOODLE
    CONTAINER_DB
  )

  for var in "${vars[@]}"; do
    if [[ -z "${!var:-}" ]]; then
      print_err "Fehler: Variable '$var' fehlt in .env."
      missing=1
    fi
  done

  if [[ "$missing" -ne 0 ]]; then
    exit 1
  fi

  export MYSQL_ROOT_PASSWORD_OLD="${MYSQL_ROOT_PASSWORD_OLD:-$MYSQL_ROOT_PASSWORD}"
}

read_moodle_cfg_value() {
  local key="$1"
  local cfg="/var/www/html/config.php"

  if [[ ! -f "$cfg" ]]; then
    echo ""
    return 0
  fi

  # Erst per Regex lesen. Das ist sicherer, weil Moodle config.php sonst CLI_SCRIPT verlangt.
  local value
  value="$(sed -n "s/.*\\\$CFG->$key[[:space:]]*=[[:space:]]*['\"]\([^'\"]*\)['\"].*/\1/p" "$cfg" | head -n 1)"

  if [[ -n "$value" ]]; then
    echo "$value"
    return 0
  fi

  # Fallback per PHP, mit CLI_SCRIPT korrekt gesetzt.
  if command -v php >/dev/null 2>&1; then
    php -r '
      define("CLI_SCRIPT", true);
      $key = $argv[1];
      $CFG = new stdClass();
      include "/var/www/html/config.php";
      if (isset($CFG->{$key})) {
        echo $CFG->{$key};
      }
    ' "$key" 2>/dev/null || true
  fi
}

ensure_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    print_cmsg "Dieses Skript muss mit sudo oder als root ausgefuehrt werden."
    exec sudo bash "$0" "$@"
  fi
}

setup_user_paths() {
  REAL_USER="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"
  REAL_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6 || true)"

  if [[ -z "$REAL_HOME" || ! -d "$REAL_HOME" ]]; then
    REAL_HOME="/root"
  fi

  SHELL_RC="$REAL_HOME/.bashrc"
}

check_disk_space() {
  local free_kb
  free_kb="$(df -Pk / | awk 'NR==2 {print $4}')"
  local min_kb=$((6 * 1024 * 1024))

  if (( free_kb < min_kb )); then
    print_err "Fehler: Zu wenig freier Speicher auf /."
    print_err "Frei: $((free_kb / 1024)) MB, benoetigt: mindestens 6144 MB."
    print_err "Bereinigen:"
    print_err "  docker builder prune -af"
    print_err "  docker image prune -af"
    print_err "  sudo apt clean"
    exit 1
  fi
}

prepare_apt() {
  print_cmsg "APT-Quellen werden vorbereitet..." | tee -a "$LOG_FILE"

  # Kaputte NodeSource-Quelle entfernen. Diese Quelle verursacht bei dir 404 auf Ubuntu Jammy.
  for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
    [[ -f "$file" ]] || continue
    sed -i.bak '/deb.nodesource.com\/node_18.x/d' "$file" || true
  done

  mkdir -p /etc/apt/keyrings

  if command -v gpg >/dev/null 2>&1; then
    rm -f /etc/apt/keyrings/charm.gpg
    curl -fsSL https://repo.charm.sh/apt/gpg.key | gpg --batch --yes --dearmor -o /etc/apt/keyrings/charm.gpg
    echo "deb [signed-by=/etc/apt/keyrings/charm.gpg] https://repo.charm.sh/apt/ * *" > /etc/apt/sources.list.d/charm.list
  fi

  apt update
  apt install gum jq dos2unix curl ca-certificates -y
}

write_compose_files() {
  print_cmsg "Docker-Compose-Dateien werden geschrieben..." | tee -a "$LOG_FILE"

  cat > "$INSTALL_DIR/tools/moodle-migration/docker-compose.yml" <<'YAML'
services:
  db:
    image: ${MARIADB_IMAGE:-mariadb:10.6}
    container_name: ${CONTAINER_DB}
    restart: always
    environment:
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD}
      MYSQL_DATABASE: ${MYSQL_DATABASE}
      MYSQL_USER: ${MYSQL_USER}
      MYSQL_PASSWORD: ${MYSQL_PASSWORD}
    volumes:
      - db_data:/var/lib/mysql
    networks:
      - moodle-net

  moodle:
    image: moodle-custom:latest
    container_name: ${CONTAINER_MOODLE}
    restart: always
    ports:
      - "80:80"
    depends_on:
      - db
    volumes:
      - moodledata:/var/www/moodledata
    networks:
      - moodle-net

networks:
  moodle-net:
    driver: bridge

volumes:
  db_data:
    name: moodle-migration_db_data
  moodledata:
    name: moodle-migration_moodledata
YAML

  cat > "$INSTALL_DIR/docker-compose.yml" <<'YAML'
services:
  db:
    image: mariadb:10.11
    container_name: ${CONTAINER_DB}
    restart: always
    environment:
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD}
      MYSQL_DATABASE: ${MYSQL_DATABASE}
      MYSQL_USER: ${MYSQL_USER}
      MYSQL_PASSWORD: ${MYSQL_PASSWORD}
    volumes:
      - db_data:/var/lib/mysql
    networks:
      - moodle-net

  moodle:
    image: moodle-custom:latest
    container_name: ${CONTAINER_MOODLE}
    restart: always
    ports:
      - "80:80"
    depends_on:
      - db
    volumes:
      - moodledata:/var/www/moodledata
    networks:
      - moodle-net

networks:
  moodle-net:
    driver: bridge

volumes:
  db_data:
    name: moodle-migration_db_data
  moodledata:
    name: moodle-migration_moodledata
YAML
}

write_migration_dockerfile() {
  local branch="$1"
  local php_image="$2"

  cat > "$INSTALL_DIR/tools/moodle-migration/Dockerfile" <<EOF
FROM moodlehq/moodle-php-apache:${php_image}

LABEL maintainer="Luca Vatrella"
LABEL version="1.0."

RUN rm -rf /var/www/html/* /var/www/html/.[!.]* /var/www/html/..?* || true

RUN git clone --depth 1 --branch ${branch} https://github.com/moodle/moodle.git /var/www/html && \\
    rm -rf /var/www/html/.git

COPY config.php /var/www/html/config.php
COPY php.ini /usr/local/etc/php/conf.d/99-moodle.ini

RUN mkdir -p /var/www/moodledata && \\
    chown -R www-data:www-data /var/www/html /var/www/moodledata && \\
    chmod -R 755 /var/www/html && \\
    chmod -R 0777 /var/www/moodledata
EOF
}

write_moodle_config() {
  local target="$1"

  cat > "$target" <<EOF
<?php

unset(\$CFG);
global \$CFG;
\$CFG = new stdClass();

\$CFG->dbtype    = 'mariadb';
\$CFG->dblibrary = 'native';
\$CFG->dbhost    = 'db';
\$CFG->dbname    = '${MYSQL_DATABASE}';
\$CFG->dbuser    = '${MYSQL_USER}';
\$CFG->dbpass    = '${MYSQL_PASSWORD}';
\$CFG->prefix    = '${DB_PREFIX}';
\$CFG->dboptions = array (
  'dbpersist' => 0,
  'dbport' => '',
  'dbsocket' => '',
  'dbcollation' => 'utf8mb4_unicode_ci',
);

\$CFG->wwwroot   = 'http://localhost:80';
\$CFG->dataroot  = '/var/www/moodledata';
\$CFG->admin     = 'admin';

\$CFG->directorypermissions = 0777;

require_once(__DIR__ . '/lib/setup.php');
EOF
}

patch_old_apache() {
  print_cmsg "Apache-Ports und alte Moodle-Konfiguration werden angepasst..." | tee -a "$LOG_FILE"

  if [[ -f /etc/apache2/ports.conf ]]; then
    cp -n /etc/apache2/ports.conf /etc/apache2/ports.conf.bak || true
    sed -i 's/^\s*Listen\s\+80$/Listen 8080/' /etc/apache2/ports.conf
  fi

  local site_conf="/etc/apache2/sites-available/000-default.conf"
  if [[ -f "$site_conf" ]]; then
    cp -n "$site_conf" "${site_conf}.bak" || true
    sed -i "s/<VirtualHost \*:80>/<VirtualHost *:8080>/g" "$site_conf"
  fi

  local moodle_cfg="/var/www/html/config.php"
  if [[ -f "$moodle_cfg" ]]; then
    cp -n "$moodle_cfg" "${moodle_cfg}.bak" || true
    sed -i "s|\\\$CFG->wwwroot\s*=.*|\\\$CFG->wwwroot = 'http://localhost:8080';|g" "$moodle_cfg"
  fi

  local f="/var/www/html/theme/boost/templates/columns2.mustache"
  if [[ -f "$f" ]] && ! grep -q "Diese Moodle-Seite ist" "$f"; then
    cp -n "$f" "$f.bak" || true
    awk '/{{> theme_boost\/navbar }}/ {print; print "<div style=\"background-color: #f8d7da; color: #721c24; text-align: center; padding: 20px; font-weight: bold; font-size: 24px;\"><br>Diese Moodle-Seite ist <strong>veraltet</strong> und wird <strong>nicht mehr gewartet</strong>. Bitte verwende stattdessen <a href=\"http://localhost:80\" style=\"color: #721c24; font-weight: bold; text-decoration: none;\">http://localhost:80</a></div>"; next}1' "$f" > "${f}.new"
    mv "${f}.new" "$f"
  fi

  if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet apache2; then
    systemctl reload apache2 || true
  fi
}

wait_for_db() {
  print_cmsg "Warte auf MariaDB-Login..." | tee -a "$LOG_FILE"

  local tries=0
  until docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$CONTAINER_DB" \
    mariadb -u"$MYSQL_ROOT_USER" -e "SELECT 1;" >/dev/null 2>&1; do
    tries=$((tries + 1))
    if (( tries > 90 )); then
      print_err "MariaDB ist nicht erreichbar oder das Root-Passwort stimmt nicht."
      docker logs "$CONTAINER_DB" --tail=80 || true
      exit 1
    fi
    sleep 2
  done

  print_cmsg "MariaDB ist bereit." | tee -a "$LOG_FILE"
}

wait_for_moodle_container() {
  local tries=0
  until docker exec "$CONTAINER_MOODLE" test -f /var/www/html/admin/cli/upgrade.php >/dev/null 2>&1; do
    tries=$((tries + 1))
    if (( tries > 60 )); then
      print_err "Moodle-Container ist nicht korrekt gestartet."
      docker logs "$CONTAINER_MOODLE" --tail=80 || true
      exit 1
    fi
    sleep 2
  done
}

run_moodle_upgrade() {
  local version_label="$1"

  print_cmsg "Starte Container fuer Moodle $version_label..." | tee -a "$LOG_FILE"
  docker compose up -d
  wait_for_db
  wait_for_moodle_container

  print_cmsg "Moodle wird auf Version $version_label aktualisiert..." | tee -a "$LOG_FILE"
  docker exec -u www-data "$CONTAINER_MOODLE" \
    php /var/www/html/admin/cli/upgrade.php --non-interactive

  docker exec -u www-data "$CONTAINER_MOODLE" \
    php /var/www/html/admin/cli/purge_caches.php || true

  docker compose down
}

dump_old_database() {
  mkdir -p "$MIGRATION_DUMP_DIR"

  OLD_DB_NAME="${OLD_MYSQL_DATABASE:-$(read_moodle_cfg_value dbname)}"
  OLD_DB_USER="${OLD_MYSQL_USER:-root}"
  OLD_DB_PASS="${OLD_MYSQL_PASSWORD:-$MYSQL_ROOT_PASSWORD_OLD}"
  OLD_DB_PREFIX="$(read_moodle_cfg_value prefix)"
  OLD_MOODLE_DATAROOT="$(read_moodle_cfg_value dataroot)"

  OLD_DB_NAME="${OLD_DB_NAME:-moodle}"
  OLD_DB_PREFIX="${OLD_DB_PREFIX:-mdl_}"
  OLD_MOODLE_DATAROOT="${OLD_MOODLE_DATAROOT:-/var/www/moodledata}"

  DB_PREFIX="$OLD_DB_PREFIX"

  if [[ ! "$DB_PREFIX" =~ ^[A-Za-z0-9_]+$ ]]; then
    print_err "Fehler: Ungueltiger Moodle-Tabellenprefix: $DB_PREFIX"
    exit 1
  fi

  if [[ -f /var/www/html/version.php ]]; then
    MOODLE_VERSION="$(sed -n "s/.*\\\$release *= *'\([0-9.]*\).*/\1/p" /var/www/html/version.php | head -n 1)"
  else
    MOODLE_VERSION="unknown"
  fi
  MOODLE_VERSION="${MOODLE_VERSION:-unknown}"

  DUMP_FILE="${MIGRATION_DUMP_DIR}/${MOODLE_VERSION}-${TIMESTAMP}.sql"

  print_cmsg "Erstelle Datenbank-Dump der alten Moodle-DB '$OLD_DB_NAME'..." | tee -a "$LOG_FILE"

  if ! MYSQL_PWD="$OLD_DB_PASS" mysqldump \
      --single-transaction \
      --quick \
      --default-character-set=utf8mb4 \
      -u "$OLD_DB_USER" \
      "$OLD_DB_NAME" > "$DUMP_FILE"; then

    print_cmsg "Dump mit Benutzer '$OLD_DB_USER' fehlgeschlagen. Versuche Moodle-DB-Benutzer aus config.php..." | tee -a "$LOG_FILE"

    local cfg_user cfg_pass
    cfg_user="$(read_moodle_cfg_value dbuser)"
    cfg_pass="$(read_moodle_cfg_value dbpass)"

    if [[ -z "$cfg_user" ]]; then
      print_err "Fehler: Alter DB-Benutzer konnte nicht ermittelt werden."
      exit 1
    fi

    MYSQL_PWD="$cfg_pass" mysqldump \
      --single-transaction \
      --quick \
      --default-character-set=utf8mb4 \
      -u "$cfg_user" \
      "$OLD_DB_NAME" > "$DUMP_FILE"
  fi

  if [[ ! -s "$DUMP_FILE" ]]; then
    print_err "Fehler: Datenbank-Dump ist leer oder wurde nicht erstellt: $DUMP_FILE"
    exit 1
  fi

  if ! grep -q "${DB_PREFIX}config" "$DUMP_FILE"; then
    print_err "Fehler: Dump enthaelt keine Moodle-Konfigurationstabelle '${DB_PREFIX}config'."
    exit 1
  fi

  print_cmsg "Dump erstellt: $DUMP_FILE" | tee -a "$LOG_FILE"
  print_cmsg "Alter Moodle-Dataroot: $OLD_MOODLE_DATAROOT" | tee -a "$LOG_FILE"
}

import_database() {
  print_cmsg "Importiere alte Moodle-Datenbank in neue Docker-DB..." | tee -a "$LOG_FILE"

  docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$CONTAINER_DB" \
    mariadb -u"$MYSQL_ROOT_USER" \
    -e "CREATE DATABASE IF NOT EXISTS \`${MYSQL_DATABASE}\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"

  docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$CONTAINER_DB" \
    mariadb -u"$MYSQL_ROOT_USER" "$MYSQL_DATABASE" < "$DUMP_FILE"

  print_cmsg "Pruefe importierte Moodle-Datenbank..." | tee -a "$LOG_FILE"

  docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$CONTAINER_DB" \
    mariadb -u"$MYSQL_ROOT_USER" "$MYSQL_DATABASE" \
    -e "SELECT value AS moodle_db_version FROM \`${DB_PREFIX}config\` WHERE name='version';"

  docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$CONTAINER_DB" \
    mariadb -u"$MYSQL_ROOT_USER" "$MYSQL_DATABASE" \
    -e "SELECT COUNT(*) AS course_count FROM \`${DB_PREFIX}course\`;"
}

copy_moodledata() {
  print_cmsg "Kopiere moodledata in den Docker-Container..." | tee -a "$LOG_FILE"

  if [[ -d "$OLD_MOODLE_DATAROOT" ]]; then
    docker compose up -d moodle
    wait_for_db
    wait_for_moodle_container

    docker exec "$CONTAINER_MOODLE" mkdir -p /var/www/moodledata
    docker cp "${OLD_MOODLE_DATAROOT}/." "$CONTAINER_MOODLE":/var/www/moodledata/
    docker exec "$CONTAINER_MOODLE" chown -R www-data:www-data /var/www/moodledata

    docker compose down
  else
    print_cmsg "Warnung: Moodledata wurde nicht gefunden: $OLD_MOODLE_DATAROOT" | tee -a "$LOG_FILE"
    print_cmsg "Die Kurse sind in der DB, aber Dateien/Uploads fehlen dann eventuell." | tee -a "$LOG_FILE"
  fi
}

build_moodle_image() {
  local label="$1"
  local branch="$2"
  local php_image="$3"

  print_cmsg "Baue Moodle $label Image..." | tee -a "$LOG_FILE"
  write_migration_dockerfile "$branch" "$php_image"
  docker build -t moodle-custom:latest -t "moodle-custom:$label" --no-cache -f Dockerfile .
  docker builder prune -f >/dev/null 2>&1 || true
}

install_shell_helpers() {
  if [[ -f "$SHELL_RC" ]] && grep -q "moodle-up()" "$SHELL_RC"; then
    print_cmsg "Funktionen existieren bereits in $SHELL_RC - ueberspringe Hinzufuegen." | tee -a "$LOG_FILE"
    return
  fi

  {
    echo ""
    echo "moodle-up() { (cd \"$INSTALL_DIR\" && docker compose up -d && docker compose ps && firefox http://localhost 2>/dev/null || true); }"
    echo "moodle-down() { (cd \"$INSTALL_DIR\" && docker compose down); }"
    echo "moodle-status() { (cd \"$INSTALL_DIR\" && sudo ./tools/moodle-status/moodle-status.sh \"\$@\"); }"
  } >> "$SHELL_RC"

  print_cmsg "Funktionen 'moodle-up', 'moodle-down' und 'moodle-status' wurden zu $SHELL_RC hinzugefuegt." | tee -a "$LOG_FILE"
}

final_verify() {
  print_cmsg "Fuehre Abschlusspruefung durch..." | tee -a "$LOG_FILE"

  cd "$INSTALL_DIR"
  docker compose up -d
  sleep 8

  docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$CONTAINER_DB" \
    mariadb -u"$MYSQL_ROOT_USER" "$MYSQL_DATABASE" \
    -e "SELECT COUNT(*) AS course_count FROM \`${DB_PREFIX}course\`;"

  docker exec -u www-data "$CONTAINER_MOODLE" \
    php /var/www/html/admin/cli/purge_caches.php || true

  docker compose ps
}

main() {
  ensure_root "$@"
  setup_user_paths
  load_env_file
  require_env_vars

  LOG_FILE="$LOG_DIR/install.log"
  MIGRATION_DUMP_DIR="$INSTALL_DIR/dumps/migration"

  mkdir -p "$INSTALL_DIR/logs" "$LOG_DIR" "$INSTALL_DIR/dumps" "$MIGRATION_DUMP_DIR"
  : > "$LOG_FILE"

  clear || true

  cat <<EOF | tee -a "$LOG_FILE"
$(printf '\033[38;5;33m')
-------------------------------------------------------------------------------------------
 __  __              _ _       ___          _             _         _        _ _
|  \/  |___  ___  __| | |___  |   \ ___  __| |_____ _ _  (_)_ _  __| |_ __ _| | |___ _ _
| |\/| / _ \/ _ \/ _\` | / -_) | |) / _ \/ _| / / -_) '_| | | ' \(_-<  _/ _\` | | / -_) '_|
|_|  |_\___/\___/\__,_|_\___| |___/\___/\__|_\_\___|_|   |_|_||_/__/\__\__,_|_|_\___|_|
-------------------------------------------------------------------------------------------
$(printf '\033[0m')
EOF

  print_cmsg "Moodle-Docker-Installer $VER" | tee -a "$LOG_FILE"

  require_cmd docker
  docker compose version >/dev/null
  check_disk_space
  prepare_apt

  print_cmsg "Erforderliche Verzeichnisse unter $INSTALL_DIR werden erstellt..." | tee -a "$LOG_FILE"
  mkdir -p "$INSTALL_DIR/tools" \
           "$INSTALL_DIR/tools/moodle-migration" \
           "$INSTALL_DIR/tools/moodle-status" \
           "$INSTALL_DIR/dumps" \
           "$INSTALL_DIR/dumps/migration" \
           "$INSTALL_DIR/logs/moodle" \
           "$LOG_DIR/apache" \
           "$LOG_DIR/mariadb"

  print_cmsg "Dateien werden nach $INSTALL_DIR kopiert..." | tee -a "$LOG_FILE"

  if [[ -d "$SCRIPT_DIR/docker" ]]; then
    cp -a "$SCRIPT_DIR/docker/." "$INSTALL_DIR/"
  fi

  if [[ -d "$SCRIPT_DIR/moodle-status" ]]; then
    rm -rf "$INSTALL_DIR/tools/moodle-status"
    cp -a "$SCRIPT_DIR/moodle-status" "$INSTALL_DIR/tools/"
  fi

  if [[ -d "$SCRIPT_DIR/moodle-migration" ]]; then
    rm -rf "$INSTALL_DIR/tools/moodle-migration"
    cp -a "$SCRIPT_DIR/moodle-migration" "$INSTALL_DIR/tools/"
  else
    mkdir -p "$INSTALL_DIR/tools/moodle-migration"
  fi

  cp -a "$SCRIPT_DIR/.env" "$INSTALL_DIR/.env"
  ln -sfn "$INSTALL_DIR/.env" "$INSTALL_DIR/tools/moodle-migration/.env"
  ln -sfn "$INSTALL_DIR/.env" "$INSTALL_DIR/tools/moodle-status/.env" 2>/dev/null || true

  write_compose_files

  OLD_DB_PREFIX="$(read_moodle_cfg_value prefix)"
  DB_PREFIX="${OLD_DB_PREFIX:-mdl_}"

  write_moodle_config "$INSTALL_DIR/config.php"
  write_moodle_config "$INSTALL_DIR/tools/moodle-migration/config.php"

  if [[ ! -f "$INSTALL_DIR/tools/moodle-migration/php.ini" ]]; then
    cat > "$INSTALL_DIR/tools/moodle-migration/php.ini" <<'EOF'
max_input_vars = 5000
upload_max_filesize = 512M
post_max_size = 512M
memory_limit = 512M
max_execution_time = 300
EOF
  fi

  patch_old_apache
  dump_old_database

  cd "$INSTALL_DIR/tools/moodle-migration"

  print_cmsg "Alte Docker-Container und Volumes der Migration werden entfernt..." | tee -a "$LOG_FILE"
  docker compose down -v || true
  docker rm -f "$CONTAINER_DB" "$CONTAINER_MOODLE" 2>/dev/null || true
  docker volume rm moodle-migration_db_data moodle-migration_moodledata 2>/dev/null || true

  build_moodle_image "401" "MOODLE_401_STABLE" "7.4"

  print_cmsg "Starte MariaDB 10.6 fuer Import..." | tee -a "$LOG_FILE"
  export MARIADB_IMAGE="mariadb:10.6"
  docker compose up -d db
  wait_for_db
  import_database

  copy_moodledata

  run_moodle_upgrade "4.1"

  build_moodle_image "402" "MOODLE_402_STABLE" "8.2"
  run_moodle_upgrade "4.2"

  print_cmsg "Wechsle MariaDB fuer finalen Betrieb auf 10.11..." | tee -a "$LOG_FILE"
  export MARIADB_IMAGE="mariadb:10.11"

  build_moodle_image "500" "MOODLE_500_STABLE" "8.2"
  run_moodle_upgrade "5.0"

  docker image prune -f >/dev/null 2>&1 || true

  install_shell_helpers

  print_cmsg "Fuehre 'source ~/.bashrc' aus oder starte dein Terminal neu, um die neuen Funktionen zu aktivieren." | tee -a "$LOG_FILE"

  final_verify

  gum style --border normal --margin "1" --padding "1 2" --border-foreground 33 <<EOF | tee -a "$LOG_FILE"
-----------------------------------------------------------------------------------------
                           Moodle-Docker-Installation abgeschlossen!
-----------------------------------------------------------------------------------------

 Moodle starten:
   cd $INSTALL_DIR && docker compose up -d
   Status: docker compose ps
   Zugriff: http://localhost:80

 Moodle stoppen:
   cd $INSTALL_DIR && docker compose down

 Funktionen:
   moodle-up     -> Startet Moodle und oeffnet die Webseite
   moodle-down   -> Stoppt die Container
   moodle-status -> Zeigt die Moodle-Statusseite an

 Altes System:
   http://localhost:8080

 Logdatei:
   $LOG_FILE
EOF
}

main "$@"

