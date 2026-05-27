#!/bin/bash
set -Eeuo pipefail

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

if [[ "$EUID" -ne 0 ]]; then
  print_cmsg "Dieses Skript muss mit sudo oder als root ausgeführt werden." >&2
  exec sudo "$0" "$@"
fi

if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  print_cmsg ".env-Datei gefunden und geladen."
else
  print_cmsg ".env-Datei wurde unter $SCRIPT_DIR nicht gefunden. Beende Skript."
  exit 1
fi

: "${INSTALL_DIR:?INSTALL_DIR fehlt in .env}"
: "${LOG_DIR:?LOG_DIR fehlt in .env}"
: "${MYSQL_ROOT_PASSWORD:?MYSQL_ROOT_PASSWORD fehlt in .env}"
: "${MYSQL_ROOT_PASSWORD_OLD:?MYSQL_ROOT_PASSWORD_OLD fehlt in .env}"
: "${MYSQL_DATABASE:?MYSQL_DATABASE fehlt in .env}"
: "${MYSQL_USER:?MYSQL_USER fehlt in .env}"
: "${MYSQL_PASSWORD:?MYSQL_PASSWORD fehlt in .env}"

OLD_MOODLEDATA_DIR="${OLD_MOODLEDATA_DIR:-/var/moodledata}"
MOODLE_WWWROOT="${MOODLE_WWWROOT:-http://localhost}"

TARGET_USER="${SUDO_USER:-root}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
SHELL_RC="$TARGET_HOME/.bashrc"

MIGRATION_DIR="$INSTALL_DIR/tools/moodle-migration"
STATUS_DIR="$INSTALL_DIR/tools/moodle-status"
MIGRATION_DUMP_DIR="$INSTALL_DIR/dumps/migration"
LOG_FILE="$LOG_DIR/install.log"

mkdir -p "$LOG_DIR"
touch "$LOG_FILE"

set_env_var() {
  local file="$1"
  local key="$2"
  local value="$3"

  touch "$file"

  if grep -q "^${key}=" "$file"; then
    sed -i -E "s|^${key}=.*|${key}=${value}|" "$file"
  else
    echo "${key}=${value}" >> "$file"
  fi
}

wait_for_db() {
  print_cmsg "Warte auf MariaDB..." | tee -a "$LOG_FILE"

  for i in {1..60}; do
    if docker exec moodle-db-migration mariadb-admin ping \
      -h localhost \
      -uroot \
      -p"${MYSQL_ROOT_PASSWORD}" \
      --silent >/dev/null 2>&1; then
      print_cmsg "MariaDB ist bereit." | tee -a "$LOG_FILE"
      return 0
    fi

    sleep 2
  done

  print_cmsg "MariaDB wurde nicht rechtzeitig bereit." | tee -a "$LOG_FILE"
  docker logs moodle-db-migration || true
  exit 1
}

set_moodle_dockerfile_version() {
  local php_version="$1"
  local moodle_branch="$2"

  sed -i -E "s|^FROM moodlehq/moodle-php-apache:.*|FROM moodlehq/moodle-php-apache:${php_version}|" Dockerfile
  sed -i -E "s|--branch MOODLE_[0-9]+_STABLE|--branch ${moodle_branch}|" Dockerfile
}

run_upgrade_step() {
  local step_tag="$1"
  local php_version="$2"
  local moodle_branch="$3"
  local mariadb_version="$4"
  local keep_running="${5:-false}"

  print_cmsg "Starte Upgrade-Step: Moodle ${step_tag}, PHP ${php_version}, MariaDB ${mariadb_version}" | tee -a "$LOG_FILE"

  export MARIADB_VERSION="$mariadb_version"
  set_env_var "$INSTALL_DIR/.env" "MARIADB_VERSION" "$mariadb_version"
  set_env_var "$INSTALL_DIR/.env" "MOODLE_WWWROOT" "$MOODLE_WWWROOT"

  set_moodle_dockerfile_version "$php_version" "$moodle_branch"

  docker build \
    -t moodle-custom:latest \
    -t "moodle-custom:${step_tag}" \
    --no-cache \
    -f Dockerfile . | tee -a "$LOG_FILE"

  docker compose up -d | tee -a "$LOG_FILE"

  wait_for_db

  if [[ "$mariadb_version" == "10.11" ]]; then
    print_cmsg "Führe MariaDB-Upgrade-Prüfung aus..." | tee -a "$LOG_FILE"
    docker exec moodle-db-migration mariadb-upgrade \
      -uroot \
      -p"${MYSQL_ROOT_PASSWORD}" || true
  fi

  print_cmsg "Führe Moodle upgrade.php aus..." | tee -a "$LOG_FILE"
  docker exec -u www-data moodle-migration \
    php /var/www/html/admin/cli/upgrade.php --non-interactive | tee -a "$LOG_FILE"

  print_cmsg "Leere Moodle-Caches..." | tee -a "$LOG_FILE"
  docker exec -u www-data moodle-migration \
    php /var/www/html/admin/cli/purge_caches.php | tee -a "$LOG_FILE"

  if [[ "$keep_running" != "true" ]]; then
    docker compose down | tee -a "$LOG_FILE"
  fi
}

clear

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

print_cmsg "Moodle Docker Migration ${VER}" | tee -a "$LOG_FILE"

print_cmsg "Installiere benötigte Pakete..." | tee -a "$LOG_FILE"
apt update | tee -a "$LOG_FILE"
apt install -y curl ca-certificates jq rsync mariadb-client | tee -a "$LOG_FILE"

if ! command -v docker >/dev/null 2>&1; then
  print_cmsg "Docker wurde nicht gefunden. Bitte Docker zuerst installieren."
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  print_cmsg "Docker Compose Plugin wurde nicht gefunden."
  exit 1
fi

print_cmsg "Erstelle Verzeichnisse unter $INSTALL_DIR..." | tee -a "$LOG_FILE"

mkdir -p "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR/tools"
mkdir -p "$MIGRATION_DIR"
mkdir -p "$STATUS_DIR"
mkdir -p "$INSTALL_DIR/dumps"
mkdir -p "$MIGRATION_DUMP_DIR"
mkdir -p "$INSTALL_DIR/logs"
mkdir -p "$INSTALL_DIR/logs/moodle"
mkdir -p "$LOG_DIR/apache"
mkdir -p "$LOG_DIR/mariadb"
mkdir -p "$INSTALL_DIR/moodledata"

print_cmsg "Kopiere Projektdateien..." | tee -a "$LOG_FILE"

if [[ -d "$SCRIPT_DIR/docker" ]]; then
  cp -a "$SCRIPT_DIR/docker/." "$INSTALL_DIR/"
fi

if [[ -d "$SCRIPT_DIR/moodle-status" ]]; then
  rm -rf "$STATUS_DIR"
  cp -a "$SCRIPT_DIR/moodle-status" "$STATUS_DIR"
fi

if [[ -d "$SCRIPT_DIR/moodle-migration" ]]; then
  rm -rf "$MIGRATION_DIR"
  cp -a "$SCRIPT_DIR/moodle-migration" "$MIGRATION_DIR"
else
  print_cmsg "Ordner moodle-migration wurde nicht gefunden."
  exit 1
fi

cp "$ENV_FILE" "$INSTALL_DIR/.env"
ln -sf "$INSTALL_DIR/.env" "$MIGRATION_DIR/.env"

if [[ -d "$STATUS_DIR" ]]; then
  ln -sf "$INSTALL_DIR/.env" "$STATUS_DIR/.env"
fi

set_env_var "$INSTALL_DIR/.env" "MARIADB_VERSION" "10.6"
set_env_var "$INSTALL_DIR/.env" "MOODLE_WWWROOT" "$MOODLE_WWWROOT"

print_cmsg "Kopiere moodledata..." | tee -a "$LOG_FILE"

if [[ -d "$OLD_MOODLEDATA_DIR" ]]; then
  rsync -a --delete "$OLD_MOODLEDATA_DIR/" "$INSTALL_DIR/moodledata/" | tee -a "$LOG_FILE"
else
  print_cmsg "WARNUNG: $OLD_MOODLEDATA_DIR wurde nicht gefunden. moodledata wird leer erstellt." | tee -a "$LOG_FILE"
fi

chown -R 33:33 "$INSTALL_DIR/moodledata"
chmod -R 0770 "$INSTALL_DIR/moodledata"

print_cmsg "Passe alte lokale Moodle-Instanz auf Port 8080 an..." | tee -a "$LOG_FILE"

if [[ -f /etc/apache2/ports.conf ]]; then
  cp -n /etc/apache2/ports.conf /etc/apache2/ports.conf.bak || true
  sed -i 's/^\s*Listen\s\+80$/Listen 8080/' /etc/apache2/ports.conf
fi

if [[ -f /etc/apache2/sites-available/000-default.conf ]]; then
  cp -n /etc/apache2/sites-available/000-default.conf /etc/apache2/sites-available/000-default.conf.bak || true
  sed -i "s/<VirtualHost \*:80>/<VirtualHost *:8080>/g" /etc/apache2/sites-available/000-default.conf
fi

if [[ -f /var/www/html/config.php ]]; then
  cp -n /var/www/html/config.php /var/www/html/config.php.bak || true
  sed -i "s|\\\$CFG->wwwroot[[:space:]]*=.*|\\\$CFG->wwwroot = 'http://localhost:8080';|g" /var/www/html/config.php
fi

BOOST_TEMPLATE="/var/www/html/theme/boost/templates/columns2.mustache"

if [[ -f "$BOOST_TEMPLATE" ]]; then
  cp -n "$BOOST_TEMPLATE" "$BOOST_TEMPLATE.bak" || true

  if ! grep -q "Diese Moodle-Seite ist veraltet" "$BOOST_TEMPLATE"; then
    awk '
      /{{> theme_boost\/navbar }}/ {
        print;
        print "<div style=\"background-color: #f8d7da; color: #721c24; text-align: center; padding: 20px; font-weight: bold; font-size: 24px;\"><br>Diese Moodle-Seite ist <strong>veraltet</strong> und wird <strong>nicht mehr gewartet</strong>. Bitte verwende stattdessen <a href=\"http://localhost:80\" style=\"color: #721c24; font-weight: bold; text-decoration: none;\">http://localhost:80</a></div>";
        next
      }
      1
    ' "$BOOST_TEMPLATE.bak" > "$BOOST_TEMPLATE"
  fi
fi

if systemctl is-active --quiet apache2; then
  systemctl reload apache2 || true
fi

print_cmsg "Erstelle Datenbank-Dump..." | tee -a "$LOG_FILE"

rm -f "$MIGRATION_DUMP_DIR"/*.sql
rm -f "$MIGRATION_DUMP_DIR"/*.sql.gz

if [[ -f /var/www/html/version.php ]]; then
  MOODLE_OLD_VERSION="$(sed -n "s/.*\$release *= *'\([^']*\)'.*/\1/p" /var/www/html/version.php | head -n 1)"
else
  MOODLE_OLD_VERSION="unknown"
fi

DUMP_TOOL="$(command -v mysqldump || command -v mariadb-dump || true)"

if [[ -z "$DUMP_TOOL" ]]; then
  print_cmsg "Kein mysqldump oder mariadb-dump gefunden."
  exit 1
fi

"$DUMP_TOOL" \
  -u root \
  -p"${MYSQL_ROOT_PASSWORD_OLD}" \
  --single-transaction \
  --quick \
  --default-character-set=utf8mb4 \
  "$MYSQL_DATABASE" > "${MIGRATION_DUMP_DIR}/${MOODLE_OLD_VERSION}-${TIMESTAMP}.sql"

print_cmsg "Dump erstellt: ${MIGRATION_DUMP_DIR}/${MOODLE_OLD_VERSION}-${TIMESTAMP}.sql" | tee -a "$LOG_FILE"

cd "$MIGRATION_DIR"

print_cmsg "Bereinige alte Migrationscontainer und Volumes..." | tee -a "$LOG_FILE"
docker compose down -v || true

print_cmsg "Starte Moodle-Migrationskette..." | tee -a "$LOG_FILE"

run_upgrade_step "401" "7.4" "MOODLE_401_STABLE" "10.6" "false"
run_upgrade_step "402" "8.2" "MOODLE_402_STABLE" "10.6" "false"
run_upgrade_step "500" "8.2" "MOODLE_500_STABLE" "10.11" "true"

print_cmsg "Führe Moodle Cron einmalig aus..." | tee -a "$LOG_FILE"
docker exec -u www-data moodle-migration \
  php /var/www/html/admin/cli/cron.php || true

print_cmsg "Prüfe finale Version..." | tee -a "$LOG_FILE"
docker exec moodle-migration php -v | tee -a "$LOG_FILE"
docker exec moodle-migration grep "\$release" /var/www/html/version.php | tee -a "$LOG_FILE"

if ! grep -q "moodle-up()" "$SHELL_RC"; then
  {
    echo ""
    echo "moodle-up() { (cd \"$MIGRATION_DIR\" && docker compose up -d && docker compose ps); }"
    echo "moodle-down() { (cd \"$MIGRATION_DIR\" && docker compose down); }"
    echo "moodle-logs() { (cd \"$MIGRATION_DIR\" && docker compose logs -f); }"
    echo "moodle-status() { (cd \"$STATUS_DIR\" && sudo ./moodle-status.sh \"\$@\"); }"
  } >> "$SHELL_RC"

  print_cmsg "Funktionen moodle-up, moodle-down, moodle-logs und moodle-status wurden zu $SHELL_RC hinzugefügt." | tee -a "$LOG_FILE"
else
  print_cmsg "Moodle-Funktionen existieren bereits in $SHELL_RC." | tee -a "$LOG_FILE"
fi

cat <<EOF | tee -a "$LOG_FILE"

-----------------------------------------------------------------------------------------
                         Moodle-Docker-Migration abgeschlossen
-----------------------------------------------------------------------------------------

 Neues Moodle:
   http://localhost:80

 Alte Moodle-Instanz:
   http://localhost:8080

 Container anzeigen:
   cd $MIGRATION_DIR
   docker compose ps

 Logs anzeigen:
   cd $MIGRATION_DIR
   docker compose logs -f

 Moodle stoppen:
   cd $MIGRATION_DIR
   docker compose down

 Moodle starten:
   cd $MIGRATION_DIR
   docker compose up -d

 Logdatei:
   $LOG_FILE

 Wichtig:
   Wenn du ein anderes moodledata-Verzeichnis hast, setze in .env:
   OLD_MOODLEDATA_DIR=/pfad/zum/alten/moodledata

-----------------------------------------------------------------------------------------

EOF

print_cmsg "Fertig. Führe bei Bedarf aus: source ~/.bashrc"

exit 0
