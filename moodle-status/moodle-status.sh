#!/bin/bash

set -u
shopt -s nullglob

WIDTH=100
BLUE="33"
RED="196"
GREEN="46"
YELLOW="220"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR=""
COMPOSE_FILE=""
BACKUP_DIR=""
LOG_DIR=""
STORAGE_NOTE=""

print_cmsg() {
  if [[ "${1:-}" == "-n" ]]; then
    shift
    echo -ne "\e[1m$*\e[0m"
  else
    echo -e "\e[1m$*\e[0m"
  fi
}

print_error() {
  echo -e "\e[1;91m$*\e[0m"
}

print_ok() {
  echo -e "\e[1;92m$*\e[0m"
}

print_warn() {
  echo -e "\e[1;93m$*\e[0m"
}

style_box() {
  local content="$1"
  local color="${2:-}"
  if command -v gum >/dev/null 2>&1; then
    if [[ -n "$color" ]]; then
      gum style --border rounded --padding "1 3" --width "$WIDTH" --border-foreground "$color" <<< "$content"
    else
      gum style --border rounded --padding "1 3" --width "$WIDTH" <<< "$content"
    fi
  else
    printf '%s\n' "$content"
  fi
}

pause_menu() {
  echo
  read -rp "Drücke Enter, um zum Menü zurückzukehren..." _
}

find_compose_file_in_dir() {
  local dir="$1"
  local file
  for file in compose.yaml compose.yml docker-compose.yml docker-compose.yaml; do
    if [[ -f "$dir/$file" ]]; then
      echo "$dir/$file"
      return 0
    fi
  done
  return 1
}

find_project_dir_from_base() {
  local dir="$1"
  local found=""
  while [[ "$dir" != "/" ]]; do
    if found="$(find_compose_file_in_dir "$dir" 2>/dev/null)"; then
      COMPOSE_FILE="$found"
      PROJECT_DIR="$dir"
      return 0
    fi
    dir="$(dirname "$dir")"
  done
  return 1
}

find_project_dir() {
  local dir found=""

  find_project_dir_from_base "$SCRIPT_DIR" && return 0
  find_project_dir_from_base "$(pwd)" && return 0

  for dir in "$HOME/m169" "$HOME/moodle-docker" "/opt/moodle-docker" "/opt/m169"; do
    if [[ -d "$dir" ]] && found="$(find_compose_file_in_dir "$dir" 2>/dev/null)"; then
      COMPOSE_FILE="$found"
      PROJECT_DIR="$dir"
      return 0
    fi
  done

  return 1
}

compose() {
  (cd "$PROJECT_DIR" && docker compose -f "$COMPOSE_FILE" "$@")
}

check_dependencies() {
  local missing=()

  command -v docker >/dev/null 2>&1 || missing+=("docker")
  command -v tar >/dev/null 2>&1 || missing+=("tar")
  command -v sed >/dev/null 2>&1 || missing+=("sed")

  if ! docker compose version >/dev/null 2>&1; then
    missing+=("docker compose")
  fi

  if (( ${#missing[@]} > 0 )); then
    print_error "Fehlende Abhängigkeiten: ${missing[*]}"
    exit 1
  fi
}

make_writable_dir() {
  local primary="$1"
  local fallback="$2"
  local label="$3"
  local dir

  for dir in "$primary" "$fallback" "$HOME/moodle-status-data/$label"; do
    [[ -z "$dir" ]] && continue

    if mkdir -p "$dir" 2>/dev/null && touch "$dir/.write-test" 2>/dev/null; then
      rm -f "$dir/.write-test"
      echo "$dir"
      return 0
    fi

    if command -v sudo >/dev/null 2>&1; then
      sudo mkdir -p "$dir" 2>/dev/null || true
      sudo chown "$(id -u):$(id -g)" "$dir" 2>/dev/null || true
      if touch "$dir/.write-test" 2>/dev/null; then
        rm -f "$dir/.write-test"
        echo "$dir"
        return 0
      fi
    fi
  done

  return 1
}

init_paths() {
  check_dependencies

  if ! find_project_dir; then
    print_error "Keine Docker-Compose-Datei gefunden. Lege dieses Skript in dein Moodle-Projekt oder in einen Unterordner davon."
    exit 1
  fi

  local wanted_backup_dir="$PROJECT_DIR/dumps"
  local wanted_log_dir="$PROJECT_DIR/logs/moodle-backup"

  BACKUP_DIR="$(make_writable_dir "$wanted_backup_dir" "$SCRIPT_DIR/dumps" "dumps")" || {
    print_error "Kein beschreibbares Sicherungsverzeichnis gefunden."
    exit 1
  }

  LOG_DIR="$(make_writable_dir "$wanted_log_dir" "$SCRIPT_DIR/logs/moodle-backup" "logs/moodle-backup")" || {
    print_error "Kein beschreibbares Logverzeichnis gefunden."
    exit 1
  }

  if [[ "$BACKUP_DIR" != "$wanted_backup_dir" || "$LOG_DIR" != "$wanted_log_dir" ]]; then
    STORAGE_NOTE="Hinweis: Wegen Berechtigungen werden Sicherungen/Logs nicht vollständig unter $PROJECT_DIR gespeichert."
  fi
}

service_list() {
  compose config --services 2>/dev/null || true
}

container_for_service() {
  local service="$1"
  local container=""
  container="$(compose ps -q "$service" 2>/dev/null | head -n 1 || true)"
  if [[ -z "$container" ]]; then
    container="$(compose ps -a -q "$service" 2>/dev/null | head -n 1 || true)"
  fi
  [[ -n "$container" ]] && echo "$container"
}

container_exec() {
  local container="$1"
  shift
  docker exec "$container" "$@"
}

container_has_path() {
  local container="$1"
  local path="$2"
  container_exec "$container" sh -c "test -e \"\$1\"" sh "$path" >/dev/null 2>&1
}

container_has_command() {
  local container="$1"
  local command_name="$2"
  container_exec "$container" sh -c "command -v \"\$1\" >/dev/null 2>&1" sh "$command_name" >/dev/null 2>&1
}

container_has_dump_tool() {
  local container="$1"
  container_exec "$container" sh -c 'command -v mariadb-dump >/dev/null 2>&1 || command -v mysqldump >/dev/null 2>&1' >/dev/null 2>&1
}

container_has_mysql_client() {
  local container="$1"
  container_exec "$container" sh -c 'command -v mariadb >/dev/null 2>&1 || command -v mysql >/dev/null 2>&1' >/dev/null 2>&1
}

moodle_root_in_container() {
  local container="$1"
  local path
  for path in "/var/www/html" "/bitnami/moodle" "/opt/bitnami/moodle" "/var/www/moodle" "/var/www/html/moodle"; do
    if container_has_path "$container" "$path/config.php"; then
      echo "$path"
      return 0
    fi
  done
  return 1
}

find_moodle_container() {
  local service container
  while IFS= read -r service; do
    [[ -z "$service" ]] && continue
    if [[ "$service" =~ (moodle|web|app|apache|php) ]] && ! [[ "$service" =~ (db|database|mysql|mariadb|redis|adminer|phpmyadmin) ]]; then
      container="$(container_for_service "$service" || true)"
      if [[ -n "$container" ]] && moodle_root_in_container "$container" >/dev/null 2>&1; then
        echo "$container"
        return 0
      fi
    fi
  done <<< "$(service_list)"

  while IFS= read -r service; do
    [[ -z "$service" ]] && continue
    container="$(container_for_service "$service" || true)"
    if [[ -n "$container" ]] && moodle_root_in_container "$container" >/dev/null 2>&1; then
      echo "$container"
      return 0
    fi
  done <<< "$(service_list)"

  return 1
}

find_db_service_by_host() {
  local dbhost="$1"
  local service
  dbhost="${dbhost%%:*}"

  while IFS= read -r service; do
    [[ -z "$service" ]] && continue
    if [[ "$service" == "$dbhost" ]]; then
      echo "$service"
      return 0
    fi
  done <<< "$(service_list)"

  while IFS= read -r service; do
    [[ -z "$service" ]] && continue
    if [[ "$service" =~ (db|database|mysql|mariadb) ]]; then
      echo "$service"
      return 0
    fi
  done <<< "$(service_list)"

  return 1
}

find_db_container() {
  local dbhost="${1:-}"
  local service container
  service="$(find_db_service_by_host "$dbhost" 2>/dev/null || true)"
  if [[ -n "$service" ]]; then
    container="$(container_for_service "$service" || true)"
    [[ -n "$container" ]] && echo "$container" && return 0
  fi
  return 1
}

get_cfg_value() {
  local container="$1"
  local root="$2"
  local key="$3"
  container_exec "$container" sh -c "sed -n \"s/^[[:space:]]*\\\$CFG->$key[[:space:]]*=[[:space:]]*['\\\"]\\([^'\\\"]*\\)['\\\"][[:space:]]*;.*/\\1/p\" \"\$1/config.php\" | head -n 1" sh "$root" 2>/dev/null || true
}

sanitize_filename_part() {
  local value="$1"
  value="$(printf '%s' "$value" | tr ' /:()' '_____' | tr -cd 'A-Za-z0-9._+-')"
  value="$(printf '%s' "$value" | sed 's/__*/_/g; s/^_//; s/_$//')"
  [[ -z "$value" ]] && value="moodle"
  printf '%s' "$value"
}

moodle_version() {
  local container="$1"
  local root="$2"
  local version=""
  version="$(container_exec "$container" sh -c "sed -n \"s/.*\\\$release *= *'\\([^']*\\)'.*/\\1/p\" \"\$1/version.php\" 2>/dev/null | head -n 1" sh "$root" || true)"
  sanitize_filename_part "${version:-moodle}"
}

split_db_host_port() {
  local dbhost="$1"
  DB_HOST="$dbhost"
  DB_PORT=""

  if [[ "$dbhost" == *:* && "$dbhost" != *:*:* ]]; then
    DB_HOST="${dbhost%:*}"
    DB_PORT="${dbhost##*:}"
  fi
}

enable_maintenance_mode() {
  local container="$1"
  local root="$2"

  container_exec "$container" sh -c 'if command -v php >/dev/null 2>&1 && [ -f "$1/admin/cli/maintenance.php" ]; then php "$1/admin/cli/maintenance.php" --enable >/dev/null 2>&1; else exit 2; fi' sh "$root"
}

disable_maintenance_mode() {
  local container="$1"
  local root="$2"

  container_exec "$container" sh -c 'if command -v php >/dev/null 2>&1 && [ -f "$1/admin/cli/maintenance.php" ]; then php "$1/admin/cli/maintenance.php" --disable >/dev/null 2>&1; else exit 2; fi' sh "$root"
}

safe_chown_container_path() {
  local container="$1"
  local path="$2"

  container_exec "$container" sh -c 'if id www-data >/dev/null 2>&1; then chown -R www-data:www-data "$1"; elif id daemon >/dev/null 2>&1; then chown -R daemon:daemon "$1"; else exit 0; fi' sh "$path"
}

create_database_dump_in_container() {
  local container="$1"
  local dbhost="$2"
  local dbport="$3"
  local dbname="$4"
  local dbuser="$5"
  local dbpass="$6"

  docker exec \
    -e DB_HOST="$dbhost" \
    -e DB_PORT="$dbport" \
    -e DB_NAME="$dbname" \
    -e DB_USER="$dbuser" \
    -e MYSQL_PWD="$dbpass" \
    "$container" sh -s <<'SH'
set -e
DUMP_CMD="$(command -v mariadb-dump || command -v mysqldump || true)"
if [ -z "$DUMP_CMD" ]; then
  echo "Kein Datenbank-Dump-Tool im Container gefunden." >&2
  exit 2
fi
if [ -z "$DB_NAME" ] || [ -z "$DB_USER" ]; then
  echo "Datenbankname oder Datenbankbenutzer fehlt." >&2
  exit 3
fi
rm -f /tmp/moodle-db.sql
if [ -n "$DB_PORT" ]; then
  "$DUMP_CMD" --single-transaction --quick --routines --triggers --default-character-set=utf8mb4 -h"$DB_HOST" -P"$DB_PORT" -u"$DB_USER" "$DB_NAME" > /tmp/moodle-db.sql
else
  "$DUMP_CMD" --single-transaction --quick --routines --triggers --default-character-set=utf8mb4 -h"$DB_HOST" -u"$DB_USER" "$DB_NAME" > /tmp/moodle-db.sql
fi
SH
}

restore_database_dump_in_container() {
  local container="$1"
  local dbhost="$2"
  local dbport="$3"
  local dbname="$4"
  local dbuser="$5"
  local dbpass="$6"
  local dump_file="$7"

  docker cp "$dump_file" "$container:/tmp/moodle-restore.sql" || return 1

  docker exec \
    -e DB_HOST="$dbhost" \
    -e DB_PORT="$dbport" \
    -e DB_NAME="$dbname" \
    -e DB_USER="$dbuser" \
    -e MYSQL_PWD="$dbpass" \
    "$container" sh -s <<'SH'
set -e
MYSQL_CMD="$(command -v mariadb || command -v mysql || true)"
if [ -z "$MYSQL_CMD" ]; then
  echo "Kein Datenbank-Client im Container gefunden." >&2
  exit 2
fi
if [ -z "$DB_NAME" ] || [ -z "$DB_USER" ]; then
  echo "Datenbankname oder Datenbankbenutzer fehlt." >&2
  exit 3
fi
if [ -n "$DB_PORT" ]; then
  "$MYSQL_CMD" -h"$DB_HOST" -P"$DB_PORT" -u"$DB_USER" -e "CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
  "$MYSQL_CMD" -h"$DB_HOST" -P"$DB_PORT" -u"$DB_USER" "$DB_NAME" < /tmp/moodle-restore.sql
else
  "$MYSQL_CMD" -h"$DB_HOST" -u"$DB_USER" -e "CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
  "$MYSQL_CMD" -h"$DB_HOST" -u"$DB_USER" "$DB_NAME" < /tmp/moodle-restore.sql
fi
rm -f /tmp/moodle-restore.sql
SH
}

copy_path_from_container() {
  local container="$1"
  local source="$2"
  local destination="$3"
  docker cp "$container:$source" "$destination"
}

copy_path_to_container_contents() {
  local source_dir="$1"
  local container="$2"
  local destination_dir="$3"
  docker cp "$source_dir/." "$container:$destination_dir/"
}

clear_container_dir() {
  local container="$1"
  local dir="$2"
  container_exec "$container" sh -c 'mkdir -p "$1" && find "$1" -mindepth 1 -maxdepth 1 -exec rm -rf {} +' sh "$dir"
}

log_line() {
  local log_file="$1"
  shift
  printf '%s\n' "$*" | tee -a "$log_file"
}

log_bold() {
  local log_file="$1"
  shift
  print_cmsg "$*" | tee -a "$log_file"
}

show_status() {
  clear

  local compose_status compose_icon compose_message running total docker_status backups_list project_info title_box_content output

  title_box_content=$(cat <<'EOF_TITLE'
.__  __              _ _       ___          _             ___ _        _           
|  \/  |___  ___  __| | |___  |   \ ___  __| |_____ _ _  / __| |_ __ _| |_ _  _ ___
| |\/| / _ \/ _ \/ _` | / -_) | |) / _ \/ _| / / -_) '_| \__ \  _/ _` |  _| || (_-<
|_|  |_\___/\___/\__,_|_\___| |___/\___/\__|_\_\___|_|   |___/\__\__,_|\__|\_,_/__/

              Willkommen beim Moodle-Status Padge
              Dienste starten, stoppen, vollständig sichern und wiederherstellen
EOF_TITLE
)

  total="$(service_list | grep -c . || true)"
  running="$(compose ps --status running -q 2>/dev/null | grep -c . || true)"

  if (( running > 0 )); then
    compose_icon="✔"
    compose_message="Docker Compose läuft ($running/$total Dienste aktiv)"
    compose_status="$GREEN"
  else
    compose_icon="✘"
    compose_message="Kein Docker-Compose-Dienst läuft"
    compose_status="$RED"
  fi

  docker_status="$(compose ps 2>/dev/null || true)"
  [[ -z "$docker_status" ]] && docker_status="Keine Container gefunden"

  backups_list="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name '*.tar.gz' -printf '%TY-%Tm-%Td %TH:%TM  %f\n' 2>/dev/null | sort -r | head -n 10 || true)"
  [[ -z "$backups_list" ]] && backups_list="Keine Sicherungen vorhanden"

  project_info="Projektverzeichnis: $PROJECT_DIR
Compose-Datei:     $COMPOSE_FILE
Sicherungen:       $BACKUP_DIR
Logs:              $LOG_DIR"

  if [[ -n "$STORAGE_NOTE" ]]; then
    project_info="$project_info
$STORAGE_NOTE"
  fi

  output=$(printf "%s\n\n%s\n\n%s\n\n%s\n\n%s" \
    "$(style_box "$title_box_content")" \
    "$(style_box "$compose_icon   $compose_message" "$compose_status")" \
    "$(style_box "Docker-Compose-Status:
$docker_status")" \
    "$(style_box "Moodle-Sicherungen:
$backups_list")" \
    "$(style_box "$project_info" "$BLUE")")

  if command -v gum >/dev/null 2>&1; then
    gum style --border rounded --padding "1 2" --width $((WIDTH + 6)) <<< "$output"
  else
    printf '%s\n' "$output"
  fi
}

ensure_project_running() {
  local running
  running="$(compose ps --status running -q 2>/dev/null | grep -c . || true)"
  if (( running == 0 )); then
    print_cmsg "Docker Compose läuft nicht. Starte Moodle..."
    if ! compose up -d; then
      print_error "Docker Compose konnte nicht gestartet werden."
      return 1
    fi
  fi
}

start_moodle() {
  show_status
  print_cmsg "Starte Moodle..."
  if compose up -d; then
    print_ok "Moodle wurde gestartet."
  else
    print_error "Moodle konnte nicht gestartet werden."
  fi
  pause_menu
}

stop_moodle() {
  show_status
  print_cmsg "Stoppe Moodle..."
  if compose down; then
    print_ok "Moodle wurde gestoppt."
  else
    print_error "Moodle konnte nicht gestoppt werden."
  fi
  pause_menu
}

read_moodle_runtime_config() {
  local moodle="$1"
  local root="$2"

  CFG_DBTYPE="$(get_cfg_value "$moodle" "$root" "dbtype")"
  CFG_DBHOST="$(get_cfg_value "$moodle" "$root" "dbhost")"
  CFG_DBNAME="$(get_cfg_value "$moodle" "$root" "dbname")"
  CFG_DBUSER="$(get_cfg_value "$moodle" "$root" "dbuser")"
  CFG_DBPASS="$(get_cfg_value "$moodle" "$root" "dbpass")"
  CFG_DATAROOT="$(get_cfg_value "$moodle" "$root" "dataroot")"

  [[ -z "$CFG_DBHOST" ]] && CFG_DBHOST="db"
  [[ -z "$CFG_DBNAME" ]] && CFG_DBNAME="moodle"
  [[ -z "$CFG_DBUSER" ]] && CFG_DBUSER="moodle"
}

create_backup() {
  show_status

  if ! ensure_project_running; then
    pause_menu
    return 1
  fi

  local moodle root db db_dump_host db_dump_port version timestamp filename tmp_dir log_file archive_path
  local files_to_archive=()

  moodle="$(find_moodle_container || true)"
  if [[ -z "$moodle" ]]; then
    print_error "Kein Moodle-Container mit config.php gefunden."
    pause_menu
    return 1
  fi

  root="$(moodle_root_in_container "$moodle" || true)"
  if [[ -z "$root" ]]; then
    print_error "Moodle-Pfad im Container konnte nicht gefunden werden."
    pause_menu
    return 1
  fi

  read_moodle_runtime_config "$moodle" "$root"
  split_db_host_port "$CFG_DBHOST"

  db="$(find_db_container "$CFG_DBHOST" || true)"
  db_dump_host="$DB_HOST"
  db_dump_port="$DB_PORT"

  version="$(moodle_version "$moodle" "$root")"
  timestamp="$(date '+%Y%m%d-%H%M%S')"
  filename="${version}_${timestamp}_FULL.tar.gz"
  archive_path="$BACKUP_DIR/$filename"
  tmp_dir="$(mktemp -d)"
  log_file="$LOG_DIR/${filename}.log"
  : > "$log_file" || {
    print_error "Logdatei konnte nicht erstellt werden: $log_file"
    rm -rf "$tmp_dir"
    pause_menu
    return 1
  }

  log_line "$log_file" "Sicherung gestartet: $(date '+%Y-%m-%d %H:%M:%S')"
  log_line "$log_file" "Projektverzeichnis: $PROJECT_DIR"
  log_line "$log_file" "Sicherungsart: Vollständige Sicherung (Datenbank + Moodle-Dateien + moodledata)"
  log_line "$log_file" "Moodle-Container: $moodle"
  log_line "$log_file" "Moodle-Pfad: $root"
  log_line "$log_file" "Datenbank-Host aus Moodle: $CFG_DBHOST"

  log_bold "$log_file" "Aktiviere Moodle-Wartungsmodus..."
  if ! enable_maintenance_mode "$moodle" "$root" 2>&1 | tee -a "$log_file"; then
    print_warn "Wartungsmodus konnte nicht aktiviert werden. Die Sicherung wird trotzdem fortgesetzt." | tee -a "$log_file"
  fi

  if [[ -n "$db" && "$(container_has_dump_tool "$db" && echo yes || echo no)" == "yes" ]]; then
    db_dump_host="127.0.0.1"
    db_dump_port=""
    log_bold "$log_file" "Erstelle Datenbank-Dump im Datenbank-Container..."
    if ! create_database_dump_in_container "$db" "$db_dump_host" "$db_dump_port" "$CFG_DBNAME" "$CFG_DBUSER" "$CFG_DBPASS" 2>&1 | tee -a "$log_file"; then
      print_warn "Dump im Datenbank-Container fehlgeschlagen. Versuche Dump aus dem Moodle-Container..." | tee -a "$log_file"
      if ! container_has_dump_tool "$moodle" || ! create_database_dump_in_container "$moodle" "$DB_HOST" "$DB_PORT" "$CFG_DBNAME" "$CFG_DBUSER" "$CFG_DBPASS" 2>&1 | tee -a "$log_file"; then
        print_error "Datenbank-Dump fehlgeschlagen. Prüfe Datenbank-Zugangsdaten in Moodle config.php." | tee -a "$log_file"
        disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
        rm -rf "$tmp_dir"
        pause_menu
        return 1
      fi
      docker cp "$moodle:/tmp/moodle-db.sql" "$tmp_dir/db.sql"
      container_exec "$moodle" rm -f /tmp/moodle-db.sql >/dev/null 2>&1 || true
    else
      docker cp "$db:/tmp/moodle-db.sql" "$tmp_dir/db.sql"
      container_exec "$db" rm -f /tmp/moodle-db.sql >/dev/null 2>&1 || true
    fi
  else
    log_bold "$log_file" "Erstelle Datenbank-Dump aus dem Moodle-Container..."
    if ! container_has_dump_tool "$moodle" || ! create_database_dump_in_container "$moodle" "$DB_HOST" "$DB_PORT" "$CFG_DBNAME" "$CFG_DBUSER" "$CFG_DBPASS" 2>&1 | tee -a "$log_file"; then
      print_error "Datenbank-Dump fehlgeschlagen. Im Datenbank- oder Moodle-Container wurde kein funktionierendes Dump-Tool gefunden." | tee -a "$log_file"
      disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
      rm -rf "$tmp_dir"
      pause_menu
      return 1
    fi
    docker cp "$moodle:/tmp/moodle-db.sql" "$tmp_dir/db.sql"
    container_exec "$moodle" rm -f /tmp/moodle-db.sql >/dev/null 2>&1 || true
  fi

  files_to_archive+=("db.sql")

  log_bold "$log_file" "Kopiere Moodle-Dateien aus $root..."
  if copy_path_from_container "$moodle" "$root" "$tmp_dir/moodle-html" 2>&1 | tee -a "$log_file"; then
    files_to_archive+=("moodle-html")
    echo "HTML_PATH=$root" >> "$tmp_dir/backup-info.txt"
  else
    print_error "Moodle-Dateien konnten nicht kopiert werden." | tee -a "$log_file"
    disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
    rm -rf "$tmp_dir"
    pause_menu
    return 1
  fi

  if [[ -n "$CFG_DATAROOT" ]] && container_has_path "$moodle" "$CFG_DATAROOT"; then
    log_bold "$log_file" "Kopiere moodledata aus $CFG_DATAROOT..."
    if copy_path_from_container "$moodle" "$CFG_DATAROOT" "$tmp_dir/moodledata" 2>&1 | tee -a "$log_file"; then
      files_to_archive+=("moodledata")
      echo "MOODLEDATA_PATH=$CFG_DATAROOT" >> "$tmp_dir/backup-info.txt"
    else
      print_error "moodledata konnte nicht kopiert werden." | tee -a "$log_file"
      disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
      rm -rf "$tmp_dir"
      pause_menu
      return 1
    fi
  else
    print_warn "moodledata wurde nicht gefunden. Dataroot aus config.php: ${CFG_DATAROOT:-leer}" | tee -a "$log_file"
  fi

  files_to_archive+=("backup-info.txt")

  log_bold "$log_file" "Deaktiviere Moodle-Wartungsmodus..."
  if ! disable_maintenance_mode "$moodle" "$root" 2>&1 | tee -a "$log_file"; then
    print_warn "Wartungsmodus konnte nicht automatisch deaktiviert werden." | tee -a "$log_file"
  fi

  log_bold "$log_file" "Erstelle Archiv..."
  if tar -czf "$archive_path" -C "$tmp_dir" "${files_to_archive[@]}" 2>&1 | tee -a "$log_file"; then
    rm -rf "$tmp_dir"
    print_ok "Sicherung abgeschlossen: $archive_path" | tee -a "$log_file"
    print_ok "Logdatei: $log_file"
  else
    print_error "Fehler: Sicherung konnte nicht erstellt werden. Temporäre Dateien bleiben hier: $tmp_dir" | tee -a "$log_file"
  fi

  pause_menu
}

select_backup_file() {
  local selection
  local -a backups
  mapfile -t backups < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name '*.tar.gz' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 20 | cut -d' ' -f2-)

  if (( ${#backups[@]} == 0 )); then
    print_error "Keine Sicherungen in $BACKUP_DIR gefunden." >&2
    return 1
  fi

  echo "0. Abbrechen" >&2
  local i
  for i in "${!backups[@]}"; do
    printf '%s. %s\n' "$((i + 1))" "${backups[$i]}" >&2
  done
  echo >&2
  read -rp "Welche Sicherung möchtest du wiederherstellen? [0-${#backups[@]}]: " selection

  if [[ "$selection" == "0" ]]; then
    return 1
  fi

  if ! [[ "$selection" =~ ^[0-9]+$ ]] || (( selection < 1 || selection > ${#backups[@]} )); then
    print_error "Ungültige Auswahl." >&2
    return 1
  fi

  echo "${backups[$((selection - 1))]}"
}

restore_backup() {
  show_status

  if ! ensure_project_running; then
    pause_menu
    return 1
  fi

  local backup_file moodle root db restore_container restore_host restore_port tmp_dir html_path moodledata_path

  backup_file="$(select_backup_file)" || { pause_menu; return 0; }

  echo
  print_error "Achtung: Die ausgewählte Sicherung wird in die laufenden Container zurückgespielt."
  read -rp "Wirklich fortfahren? [ja/nein]: " confirm
  if [[ "$confirm" != "ja" ]]; then
    echo "Abgebrochen."
    pause_menu
    return 0
  fi

  moodle="$(find_moodle_container || true)"
  if [[ -z "$moodle" ]]; then
    print_error "Kein Moodle-Container mit config.php gefunden."
    pause_menu
    return 1
  fi

  root="$(moodle_root_in_container "$moodle" || true)"
  if [[ -z "$root" ]]; then
    print_error "Moodle-Pfad im Container konnte nicht gefunden werden."
    pause_menu
    return 1
  fi

  read_moodle_runtime_config "$moodle" "$root"
  split_db_host_port "$CFG_DBHOST"

  db="$(find_db_container "$CFG_DBHOST" || true)"
  restore_container="$moodle"
  restore_host="$DB_HOST"
  restore_port="$DB_PORT"

  if [[ -n "$db" ]] && container_has_mysql_client "$db"; then
    restore_container="$db"
    restore_host="127.0.0.1"
    restore_port=""
  elif ! container_has_mysql_client "$moodle"; then
    print_error "Kein MySQL/MariaDB-Client im Datenbank- oder Moodle-Container gefunden."
    pause_menu
    return 1
  fi

  tmp_dir="$(mktemp -d)"

  if ! tar -xzf "$backup_file" -C "$tmp_dir"; then
    print_error "Sicherung konnte nicht entpackt werden."
    rm -rf "$tmp_dir"
    pause_menu
    return 1
  fi

  print_cmsg "Aktiviere Moodle-Wartungsmodus..."
  if ! enable_maintenance_mode "$moodle" "$root"; then
    print_warn "Wartungsmodus konnte nicht aktiviert werden. Die Wiederherstellung wird trotzdem fortgesetzt."
  fi

  if [[ -d "$tmp_dir/moodle-html" ]]; then
    html_path="$root"
    if [[ -f "$tmp_dir/backup-info.txt" ]]; then
      html_path="$(grep '^HTML_PATH=' "$tmp_dir/backup-info.txt" | cut -d= -f2- || true)"
      [[ -z "$html_path" ]] && html_path="$root"
    fi
    print_cmsg "Stelle Moodle-Dateien nach $html_path wieder her..."
    if ! clear_container_dir "$moodle" "$html_path"; then
      print_error "Moodle-Dateien konnten im Container nicht vorbereitet werden."
      disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
      rm -rf "$tmp_dir"
      pause_menu
      return 1
    fi
    if ! copy_path_to_container_contents "$tmp_dir/moodle-html" "$moodle" "$html_path"; then
      print_error "Moodle-Dateien konnten nicht in den Container kopiert werden."
      disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
      rm -rf "$tmp_dir"
      pause_menu
      return 1
    fi
    safe_chown_container_path "$moodle" "$html_path" >/dev/null 2>&1 || print_warn "Rechte für $html_path konnten nicht automatisch gesetzt werden."
  fi

  if [[ -d "$tmp_dir/moodledata" ]]; then
    moodledata_path="$CFG_DATAROOT"
    if [[ -f "$tmp_dir/backup-info.txt" ]]; then
      moodledata_path="$(grep '^MOODLEDATA_PATH=' "$tmp_dir/backup-info.txt" | cut -d= -f2- || true)"
      [[ -z "$moodledata_path" ]] && moodledata_path="$CFG_DATAROOT"
    fi
    if [[ -n "$moodledata_path" ]]; then
      print_cmsg "Stelle moodledata nach $moodledata_path wieder her..."
      if ! clear_container_dir "$moodle" "$moodledata_path"; then
        print_error "moodledata konnte im Container nicht vorbereitet werden."
        disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
        rm -rf "$tmp_dir"
        pause_menu
        return 1
      fi
      if ! copy_path_to_container_contents "$tmp_dir/moodledata" "$moodle" "$moodledata_path"; then
        print_error "moodledata konnte nicht in den Container kopiert werden."
        disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
        rm -rf "$tmp_dir"
        pause_menu
        return 1
      fi
      safe_chown_container_path "$moodle" "$moodledata_path" >/dev/null 2>&1 || print_warn "Rechte für $moodledata_path konnten nicht automatisch gesetzt werden."
    fi
  fi

  if [[ -f "$tmp_dir/db.sql" ]]; then
    print_cmsg "Stelle Datenbank wieder her..."
    if ! restore_database_dump_in_container "$restore_container" "$restore_host" "$restore_port" "$CFG_DBNAME" "$CFG_DBUSER" "$CFG_DBPASS" "$tmp_dir/db.sql"; then
      print_error "Datenbank-Wiederherstellung fehlgeschlagen."
      disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || true
      rm -rf "$tmp_dir"
      pause_menu
      return 1
    fi
  fi

  rm -rf "$tmp_dir"

  print_cmsg "Deaktiviere Moodle-Wartungsmodus..."
  disable_maintenance_mode "$moodle" "$root" >/dev/null 2>&1 || print_warn "Wartungsmodus konnte nicht automatisch deaktiviert werden."

  print_cmsg "Starte Docker Compose neu, damit Moodle die wiederhergestellten Dateien sauber lädt..."
  if compose restart; then
    print_ok "Docker Compose wurde neu gestartet."
  else
    print_warn "Docker Compose konnte nicht automatisch neu gestartet werden. Starte es bei Bedarf manuell mit: docker compose restart"
  fi

  print_ok "Wiederherstellung abgeschlossen."
  pause_menu
}

main_menu() {
  while true; do
    show_status
    echo "Was möchtest du tun?"
    echo "1. Moodle starten"
    echo "2. Moodle stoppen"
    echo "3. Vollständige Sicherung erstellen"
    echo "4. Sicherung wiederherstellen"
    echo "5. Beenden"
    echo
    read -rp "Auswahl [1-5]: " choice

    case "$choice" in
      1) start_moodle ;;
      2) stop_moodle ;;
      3) create_backup ;;
      4) restore_backup ;;
      5) echo "Auf Wiedersehen!"; exit 0 ;;
      *) print_error "Ungültige Auswahl."; pause_menu ;;
    esac
  done
}

init_paths
main_menu
