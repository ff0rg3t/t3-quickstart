#!/usr/bin/env bash
#
# T3 Quickstart — установка T3 Code и OpenCode на Mac с Apple Silicon
# и добавление провайдера WeatMood в OpenCode.
#
# Запуск одной командой:
#   curl -fsSL https://raw.githubusercontent.com/ff0rg3t/t3-quickstart/main/install.sh | bash
#
# Скрипт совместим с bash 3.2 (версия из комплекта macOS).

set -euo pipefail

DEFAULT_BASE_URL="https://weatmood.ru/v1"
T3_REPO="pingdotgg/t3code"
T3_LATEST_URL="https://github.com/${T3_REPO}/releases/latest"
OPENCODE_INSTALLER="https://opencode.ai/install"
OPENCODE_MIN_MAJOR=2

TMP_DIR=""
MOUNT_DIR=""
STAGING_DIR=""
TEMP_CONFIG=""
TEMP_KEY=""
KEY_BACKUP=""
TTY_SAVED=""
T3_APP_PATH=""
OPENCODE_BIN=""
OPENCODE_VERSION=""
CONFIG_FILE=""
SECRET_FILE=""

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  BOLD=$'\033[1m'
  DIM=$'\033[2m'
  RED=$'\033[31m'
  GREEN=$'\033[32m'
  YELLOW=$'\033[33m'
  CYAN=$'\033[36m'
  RESET=$'\033[0m'
else
  BOLD=''
  DIM=''
  RED=''
  GREEN=''
  YELLOW=''
  CYAN=''
  RESET=''
fi

step() {
  printf '\n%s==>%s %s%s%s\n' "$CYAN" "$RESET" "$BOLD" "$*" "$RESET"
}

say() {
  printf '%s\n' "$*"
}

info() {
  printf '    %s\n' "$*"
}

ok() {
  printf '    %s✓%s %s\n' "$GREEN" "$RESET" "$*"
}

warn() {
  printf '    %s!%s %s\n' "$YELLOW" "$RESET" "$*"
}

fail() {
  printf '\n%sОшибка:%s %s\n' "$RED" "$RESET" "$*" >&2
  exit 1
}

restore_tty() {
  if [ -n "$TTY_SAVED" ]; then
    stty "$TTY_SAVED" <&3 2>/dev/null || true
    TTY_SAVED=""
  fi
}

cleanup() {
  restore_tty
  if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
    if hdiutil detach -quiet "$MOUNT_DIR" >/dev/null 2>&1 ||
      hdiutil detach -force -quiet "$MOUNT_DIR" >/dev/null 2>&1; then
      rmdir "$MOUNT_DIR" 2>/dev/null || true
      MOUNT_DIR=""
    fi
  fi
  if [ -n "$STAGING_DIR" ] && [ -d "$STAGING_DIR" ]; then
    rm -rf "$STAGING_DIR"
  fi
  if [ -n "$TEMP_KEY" ] && [ -e "$TEMP_KEY" ]; then
    rm -f "$TEMP_KEY"
  fi
  if [ -n "$TEMP_CONFIG" ] && [ -e "$TEMP_CONFIG" ]; then
    rm -f "$TEMP_CONFIG"
  fi
  if [ -n "$KEY_BACKUP" ] && [ -e "$KEY_BACKUP" ]; then
    rm -f "$KEY_BACKUP"
  fi
  # Если образ всё ещё смонтирован, временную папку не трогаем.
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ] && [ -z "$MOUNT_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
  return 0
}

trap cleanup EXIT
trap 'restore_tty; exit 130' INT
trap 'restore_tty; exit 143' TERM

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

# Читает строку с терминала (fd 3), поэтому работает и при запуске через curl | bash.
read_line() {
  local prompt="$1"
  local default_value="${2:-}"

  printf '%s' "$prompt" >&3
  if ! IFS= read -r REPLY_VALUE <&3; then
    printf '\n' >&3
    fail "Не удалось прочитать ответ. Запустите скрипт в интерактивном терминале."
  fi
  REPLY_VALUE="$(trim "$REPLY_VALUE")"
  if [ -z "$REPLY_VALUE" ]; then
    REPLY_VALUE="$default_value"
  fi
}

# Читает секрет, не отображая ввод на экране.
read_secret() {
  local prompt="$1"

  TTY_SAVED="$(stty -g <&3 2>/dev/null || true)"
  if [ -n "$TTY_SAVED" ]; then
    stty -echo <&3 2>/dev/null || true
  fi
  printf '%s' "$prompt" >&3

  if ! IFS= read -r REPLY_VALUE <&3; then
    restore_tty
    printf '\n' >&3
    fail "Не удалось прочитать ответ. Запустите скрипт в интерактивном терминале."
  fi

  restore_tty
  printf '\n' >&3
  REPLY_VALUE="$(trim "$REPLY_VALUE")"
}

is_valid_base_url() {
  case "$1" in
    http://*|https://*) ;;
    *) return 1 ;;
  esac
  case "$1" in
    *[[:space:]]*) return 1 ;;
  esac
  local rest="${1#*://}"
  rest="${rest%%/*}"
  [ -n "$rest" ]
}

find_t3_app() {
  local candidate
  for candidate in "/Applications/T3 Code"*.app "$HOME/Applications/T3 Code"*.app; do
    if [ -d "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

install_t3code() {
  local latest_url version number dmg_url dmg_file candidate app_source
  local app_name app_dir dest app_stage_dir app_staging

  if T3_APP_PATH="$(find_t3_app 2>/dev/null)"; then
    ok "T3 Code уже установлен: ${T3_APP_PATH}"
    return 0
  fi

  info "Определяю последнюю стабильную версию T3 Code..."
  if ! latest_url="$(curl -fsSL --connect-timeout 15 -o /dev/null -w '%{url_effective}' "$T3_LATEST_URL")"; then
    fail "Не удалось узнать последнюю версию T3 Code. Проверьте подключение к интернету."
  fi

  version="${latest_url##*/}"
  case "$version" in
    v[0-9]*) ;;
    *) fail "Не удалось определить версию T3 Code (получено: ${version})." ;;
  esac
  number="${version#v}"
  case "$number" in
    ''|*[!0-9A-Za-z._-]*) fail "Не удалось определить версию T3 Code (получено: ${version})." ;;
  esac

  dmg_url="https://github.com/${T3_REPO}/releases/download/${version}/T3-Code-${number}-arm64.dmg"
  dmg_file="${TMP_DIR}/T3-Code-${number}-arm64.dmg"

  info "Скачиваю T3 Code ${number} для Apple Silicon (около 250 МБ)..."
  if ! curl -fL --connect-timeout 15 --retry 2 --progress-bar -o "$dmg_file" "$dmg_url"; then
    fail "Не удалось скачать T3 Code. Проверьте подключение к интернету и повторите запуск."
  fi

  MOUNT_DIR="${TMP_DIR}/dmg"
  if ! mkdir -p "$MOUNT_DIR"; then
    MOUNT_DIR=""
    fail "Не удалось создать папку для монтирования образа T3 Code."
  fi
  info "Открываю образ и устанавливаю приложение..."
  if ! hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT_DIR" "$dmg_file" >/dev/null; then
    # Если hdiutil не смог подключить образ, папка остаётся пустой.
    # Если rmdir не сработал, cleanup попробует размонтировать образ.
    if rmdir "$MOUNT_DIR" 2>/dev/null; then
      MOUNT_DIR=""
    fi
    fail "Не удалось открыть образ T3 Code."
  fi

  app_source=""
  for candidate in "$MOUNT_DIR"/*.app; do
    if [ -d "$candidate" ]; then
      app_source="$candidate"
      break
    fi
  done
  if [ -z "$app_source" ]; then
    app_source="$(find "$MOUNT_DIR" -type d -name '*.app' 2>/dev/null | head -n 1 || true)"
  fi
  if [ -z "$app_source" ]; then
    fail "В образе T3 Code не найдено приложение .app."
  fi

  app_name="$(basename "$app_source")"
  if [ -d "/Applications" ] && [ -w "/Applications" ]; then
    app_dir="/Applications"
  else
    app_dir="${HOME}/Applications"
    mkdir -p "$app_dir" || fail "Не удалось создать папку ${app_dir}."
    warn "Папка /Applications недоступна для записи — устанавливаю в ${app_dir}."
  fi
  dest="${app_dir}/${app_name}"
  if [ -e "$dest" ]; then
    fail "Папка ${dest} уже существует. Удалите её или переместите и повторите запуск."
  fi

  # Копируем во временную папку рядом с итоговой, чтобы при ошибке или
  # прерывании в /Applications не осталось частично скопированное приложение.
  app_stage_dir="$(mktemp -d "${app_dir}/.T3-Code-installing.XXXXXX")" ||
    fail "Не удалось создать временную папку в ${app_dir}."
  STAGING_DIR="$app_stage_dir"
  app_staging="${app_stage_dir}/${app_name}"
  if ! ditto "$app_source" "$app_staging"; then
    fail "Не удалось скопировать T3 Code в ${app_dir}."
  fi
  if [ ! -d "$app_staging" ]; then
    fail "Установка T3 Code не завершена: скопированное приложение не найдено."
  fi
  if ! mv "$app_staging" "$dest"; then
    fail "Не удалось переместить T3 Code в ${dest}."
  fi
  if rmdir "$app_stage_dir" 2>/dev/null; then
    STAGING_DIR=""
  fi
  if [ ! -d "$dest" ]; then
    fail "Установка T3 Code не завершена: приложение ${dest} не найдено."
  fi
  xattr -dr com.apple.quarantine "$dest" >/dev/null 2>&1 || true

  if hdiutil detach -quiet "$MOUNT_DIR" >/dev/null 2>&1 ||
    hdiutil detach -force -quiet "$MOUNT_DIR" >/dev/null 2>&1; then
    rmdir "$MOUNT_DIR" 2>/dev/null || true
    MOUNT_DIR=""
  else
    warn "Не удалось размонтировать образ T3 Code: ${MOUNT_DIR}"
  fi

  T3_APP_PATH="$dest"
  ok "T3 Code ${number} установлен: ${T3_APP_PATH}"
}

opencode_major_version() {
  printf '%s\n' "${1:-}" | sed -n 's/^[^0-9]*\([0-9][0-9]*\)\..*/\1/p' | head -n 1
}

install_opencode() {
  local install_dir="${HOME}/.opencode/bin"
  local installed_bin="${install_dir}/opencode"
  local log_file="${TMP_DIR}/opencode-install.log"
  local link_path="${HOME}/.local/bin/opencode"
  local version_output="" version_major="" need_install=0

  OPENCODE_BIN="$installed_bin"

  if [ -x "$installed_bin" ]; then
    version_output="$("$installed_bin" --version 2>/dev/null | head -n 1 || true)"
    version_major="$(opencode_major_version "$version_output")"
    if [ -n "$version_major" ] && [ "$version_major" -ge "$OPENCODE_MIN_MAJOR" ]; then
      ok "OpenCode уже установлен: ${installed_bin}"
    else
      info "Установлен OpenCode ${version_output:-неизвестной версии}, нужна версия 2.x — обновляю..."
      need_install=1
    fi
  else
    info "Скачиваю и устанавливаю OpenCode (официальный установщик)..."
    need_install=1
  fi

  if [ "$need_install" = "1" ]; then
    if ! curl -fsSL --connect-timeout 15 "$OPENCODE_INSTALLER" | bash >"$log_file" 2>&1; then
      printf '\nПоследние строки журнала установки OpenCode:\n' >&2
      tail -n 20 "$log_file" >&2 || true
      fail "Не удалось установить OpenCode. Проверьте подключение к интернету и повторите запуск."
    fi
    if [ ! -x "$installed_bin" ]; then
      printf '\nПоследние строки журнала установки OpenCode:\n' >&2
      tail -n 20 "$log_file" >&2 || true
      fail "Установщик OpenCode завершился, но файл ${installed_bin} не найден."
    fi
    version_output="$("$installed_bin" --version 2>/dev/null | head -n 1 || true)"
    version_major="$(opencode_major_version "$version_output")"
    if [ -z "$version_major" ] || [ "$version_major" -lt "$OPENCODE_MIN_MAJOR" ]; then
      fail "Установленная версия OpenCode (${version_output:-неизвестная версия}) не подходит: для WeatMood нужен OpenCode 2.x."
    fi
    ok "OpenCode установлен: ${installed_bin}"
  fi

  # T3 Code ищет команды в ~/.local/bin, даже если PATH из ~/.zshrc ещё не подхвачен.
  mkdir -p "${HOME}/.local/bin" || fail "Не удалось создать папку ${HOME}/.local/bin."
  if [ ! -e "$link_path" ] && [ ! -L "$link_path" ]; then
    if ln -s "$installed_bin" "$link_path" 2>/dev/null; then
      info "Создана ссылка для T3 Code: ${link_path}"
    else
      warn "Не удалось создать ссылку ${link_path}. T3 Code может не найти OpenCode."
    fi
  elif [ ! -L "$link_path" ] || [ ! "$link_path" -ef "$installed_bin" ]; then
    warn "Файл ${link_path} уже существует и не ссылается на ${installed_bin}. T3 Code может использовать другую версию OpenCode."
  fi

  OPENCODE_VERSION="${version_output:-версия неизвестна}"
}

prompt_weatmood() {
  local attempt value

  # Переменная не должна унаследоваться дочерними процессами из окружения.
  unset WEATMOOD_API_KEY

  say "Сейчас понадобятся API-ключ WeatMood и базовый URL."
  say "Нажмите Enter, чтобы использовать ${DEFAULT_BASE_URL}."
  say ""

  attempt=0
  while :; do
    read_secret "    API-ключ WeatMood (ввод не отображается): "
    value="$REPLY_VALUE"
    if [ -z "$value" ]; then
      attempt=$((attempt + 1))
      if [ "$attempt" -ge 3 ]; then
        fail "API-ключ WeatMood не введён."
      fi
      printf '    Ключ не может быть пустым. Попробуйте ещё раз.\n' >&3
      continue
    fi
    case "$value" in
      *[[:space:]]*)
        attempt=$((attempt + 1))
        if [ "$attempt" -ge 3 ]; then
          fail "API-ключ не должен содержать пробелы и переводы строк."
        fi
        printf '    Ключ не должен содержать пробелы. Попробуйте ещё раз.\n' >&3
        continue
        ;;
    esac
    WEATMOOD_API_KEY="$value"
    break
  done

  attempt=0
  while :; do
    read_line "    Базовый URL WeatMood [${DEFAULT_BASE_URL}]: " "$DEFAULT_BASE_URL"
    value="$REPLY_VALUE"
    while [ "${value%/}" != "$value" ]; do
      value="${value%/}"
    done
    if is_valid_base_url "$value"; then
      WEATMOOD_BASE_URL="$value"
      break
    fi
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 3 ]; then
      fail "Базовый URL должен начинаться с http:// или https://, содержать адрес сервера и не содержать пробелов."
    fi
    printf '    Некорректный URL. Пример: %s\n' "$DEFAULT_BASE_URL" >&3
  done

  say ""
  ok "Данные WeatMood получены."
}

# Добавляет провайдера WeatMood в ~/.config/opencode/opencode.json,
# сохраняя остальные настройки и других провайдеров.
configure_weatmood() {
  local config_dir config_file secret_dir secret_file secret_ref
  local temp_config temp_key config_error backup_file key_backup detail rollback_note

  prompt_weatmood

  config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
  config_file="${config_dir}/opencode.json"
  secret_dir="${config_dir}/secrets"
  secret_file="${secret_dir}/weatmood.key"
  secret_ref="{file:secrets/weatmood.key}"
  config_error="${TMP_DIR}/config-error.log"

  if [ -d "$config_file" ]; then
    fail "Путь ${config_file} занят папкой. Уберите её и повторите запуск."
  fi
  if [ -d "$secret_file" ]; then
    fail "Путь ${secret_file} занят папкой. Уберите её и повторите запуск."
  fi

  umask 077
  mkdir -p "$config_dir" "$secret_dir" || fail "Не удалось создать папку ${config_dir}."
  chmod 700 "$secret_dir" 2>/dev/null || true

  # Сначала собираем новый конфиг во временном файле. Существующий opencode.json
  # и файл ключа не меняются, пока новый JSON не сформирован успешно.
  temp_config="$(mktemp "${config_dir}/.opencode.json.XXXXXX")" ||
    fail "Не удалось создать временный файл конфигурации."
  TEMP_CONFIG="$temp_config"

  if ! T3_QS_CONFIG="$config_file" \
    T3_QS_OUTPUT="$temp_config" \
    T3_QS_SECRET_REF="$secret_ref" \
    T3_QS_BASE_URL="$WEATMOOD_BASE_URL" \
    osascript -l JavaScript >/dev/null 2>"$config_error" <<'JXA'
ObjC.import('Foundation');

function run() {
  var env = $.NSProcessInfo.processInfo.environment;

  function variable(name) {
    var value = env.objectForKey(name);
    return value ? ObjC.unwrap(value) : '';
  }

  var configPath = variable('T3_QS_CONFIG');
  var outputPath = variable('T3_QS_OUTPUT');
  var secretRef = variable('T3_QS_SECRET_REF');
  var baseUrl = variable('T3_QS_BASE_URL');

  var requiredModels = {
    'glm-5.4': {
      name: 'GLM 5.4',
      limit: { context: 1048576, output: 131072 },
      capabilities: {
        tools: true,
        input: ['text', 'image'],
        output: ['text'],
        reasoning: {
          supported: true,
          toggle: true,
          effort: ['low', 'medium', 'high'],
        },
      },
    },
    'glm-5.3-flash': {
      name: 'GLM 5.3 Flash',
      limit: { context: 1048576, output: 131072 },
      capabilities: {
        tools: true,
        input: ['text', 'image'],
        output: ['text'],
        reasoning: {
          supported: true,
          toggle: true,
          effort: ['low', 'medium', 'high'],
        },
      },
    },
    'deepseek-v4.1-flash-1214': {
      name: 'DeepSeek v4.1 Flash 1214',
      limit: { context: 1000000, output: 393216 },
      capabilities: {
        tools: true,
        input: ['text', 'image'],
        output: ['text'],
        reasoning: {
          supported: true,
          toggle: true,
          effort: ['low', 'medium', 'high'],
        },
      },
    },
  };

  var config = {};
  var fileManager = $.NSFileManager.defaultManager;

  if (fileManager.fileExistsAtPath(configPath)) {
    var contents = $.NSString.stringWithContentsOfFileEncodingError(
      configPath,
      $.NSUTF8StringEncoding,
      null
    );
    if (!contents) {
      throw new Error('не удалось прочитать существующий opencode.json');
    }
    var text = ObjC.unwrap(contents);
    if (text.trim() !== '') {
      try {
        config = JSON.parse(text);
      } catch (parseError) {
        throw new Error('существующий opencode.json содержит некорректный JSON');
      }
    }
  }

  if (!config || typeof config !== 'object' || Array.isArray(config)) {
    throw new Error('opencode.json должен содержать JSON-объект');
  }
  if (typeof config.$schema !== 'string') {
    config.$schema = 'https://opencode.ai/config.json';
  }
  if (config.providers === undefined || config.providers === null) {
    config.providers = {};
  }
  if (typeof config.providers !== 'object' || Array.isArray(config.providers)) {
    throw new Error('поле providers в opencode.json имеет неожиданный формат');
  }

  var current = config.providers.weatmood;
  var provider =
    current && typeof current === 'object' && !Array.isArray(current) ? current : {};
  var settings =
    provider.settings && typeof provider.settings === 'object' && !Array.isArray(provider.settings)
      ? provider.settings
      : {};
  var models =
    provider.models && typeof provider.models === 'object' && !Array.isArray(provider.models)
      ? provider.models
      : {};

  provider.name = 'WeatMood';
  provider.package = '@opencode/ai/providers/openai-compatible';
  settings.baseURL = baseUrl;
  settings.apiKey = secretRef;
  provider.settings = settings;

  Object.keys(requiredModels).forEach(function (modelId) {
    models[modelId] = requiredModels[modelId];
  });
  provider.models = models;
  config.providers.weatmood = provider;

  var output = JSON.stringify(config, null, 2) + '\n';
  var written = $.NSString.stringWithString(output).writeToFileAtomicallyEncodingError(
    outputPath,
    true,
    $.NSUTF8StringEncoding,
    null
  );
  if (!written) {
    throw new Error('не удалось записать обновлённую конфигурацию');
  }
}
JXA
  then
    rm -f "$temp_config"
    detail="$(tail -n 1 "$config_error" 2>/dev/null | sed -e 's/^.*Error: //' -e 's/ ([0-9][0-9]*)$//' || true)"
    detail="${detail%.}"
    fail "Не удалось обновить конфигурацию OpenCode: ${detail:-проверьте файл ${config_file}}. Существующий конфиг и API-ключ не изменены."
  fi

  if [ ! -s "$temp_config" ]; then
    rm -f "$temp_config"
    fail "Не удалось сформировать конфигурацию OpenCode: получен пустой файл. Существующий конфиг и API-ключ не изменены."
  fi
  chmod 600 "$temp_config" 2>/dev/null || true

  # Ключ кладём во временный файл рядом с итоговым, чтобы заменить его одной операцией.
  temp_key="$(mktemp "${secret_dir}/.weatmood.key.XXXXXX")" || {
    rm -f "$temp_config"
    fail "Не удалось создать временный файл для API-ключа. Конфигурация не изменена."
  }
  TEMP_KEY="$temp_key"
  if ! printf '%s' "$WEATMOOD_API_KEY" >"$temp_key"; then
    rm -f "$temp_key" "$temp_config"
    fail "Не удалось сохранить API-ключ WeatMood. Конфигурация не изменена."
  fi
  chmod 600 "$temp_key" 2>/dev/null || true
  unset WEATMOOD_API_KEY

  # Копия прежнего ключа нужна, чтобы вернуть его, если не удастся заменить конфиг.
  key_backup=""
  if [ -f "$secret_file" ]; then
    key_backup="$(mktemp "${secret_dir}/.weatmood.key.prev.XXXXXX")" || {
      rm -f "$temp_key" "$temp_config"
      fail "Не удалось создать временный файл для копии прежнего API-ключа. Конфигурация не изменена."
    }
    KEY_BACKUP="$key_backup"
    if ! cp -p "$secret_file" "$key_backup"; then
      rm -f "$key_backup" "$temp_key" "$temp_config"
      KEY_BACKUP=""
      fail "Не удалось сохранить копию прежнего API-ключа. Конфигурация не изменена."
    fi
    chmod 600 "$key_backup" 2>/dev/null || true
  fi

  backup_file=""
  if [ -f "$config_file" ]; then
    backup_file="${config_file}.bak-$(date +%Y%m%d-%H%M%S)"
    if [ -e "$backup_file" ]; then
      backup_file="${backup_file}-$$"
    fi
    if ! cp -p "$config_file" "$backup_file"; then
      rm -f "$temp_key" "$temp_config" "$key_backup"
      KEY_BACKUP=""
      fail "Не удалось создать резервную копию ${config_file}. Конфигурация не изменена."
    fi
    chmod 600 "$backup_file" 2>/dev/null || true
  fi

  if ! mv -f "$temp_key" "$secret_file"; then
    rm -f "$temp_key" "$temp_config" "$key_backup"
    KEY_BACKUP=""
    fail "Не удалось сохранить API-ключ в ${secret_file}. Конфигурация не изменена."
  fi
  TEMP_KEY=""

  if ! mv -f "$temp_config" "$config_file"; then
    rollback_note="новый API-ключ удалён"
    if [ -n "$key_backup" ]; then
      if mv -f "$key_backup" "$secret_file"; then
        rollback_note="прежний API-ключ восстановлен"
      else
        rollback_note="не удалось восстановить прежний API-ключ: он остался в ${key_backup}, новый ключ — в ${secret_file}"
      fi
    else
      rm -f "$secret_file"
    fi
    KEY_BACKUP=""
    rm -f "$temp_config"
    TEMP_CONFIG=""
    fail "Не удалось заменить ${config_file}. Прежний конфиг не изменён, ${rollback_note}. Резервная копия конфига: ${backup_file:-не создавалась}."
  fi
  TEMP_CONFIG=""
  if [ -n "$key_backup" ]; then
    rm -f "$key_backup" 2>/dev/null || true
  fi
  KEY_BACKUP=""

  chmod 600 "$config_file" "$secret_file" 2>/dev/null || true
  chmod 700 "$secret_dir" 2>/dev/null || true

  CONFIG_FILE="$config_file"
  SECRET_FILE="$secret_file"

  say ""
  ok "Конфигурация OpenCode обновлена: ${CONFIG_FILE}"
  if [ -n "$backup_file" ]; then
    info "Резервная копия: ${backup_file}"
  fi
  info "API-ключ сохранён в ${SECRET_FILE} (права 600), в конфиге — ссылка на файл."
}

print_summary() {
  printf '\n%s────────────────────────────────────────────────────────────%s\n' "$DIM" "$RESET"
  printf '%sГотово!%s\n\n' "$BOLD$GREEN" "$RESET"
  printf '  T3 Code:   %s\n' "$T3_APP_PATH"
  printf '  OpenCode:  %s\n' "$OPENCODE_BIN"
  printf '  Версия:    %s\n' "$OPENCODE_VERSION"
  printf '  Конфиг:    %s\n' "$CONFIG_FILE"
  printf '  Base URL:  %s\n' "$WEATMOOD_BASE_URL"
  printf '  Модели:\n'
  printf '    • GLM 5.4 — weatmood/glm-5.4\n'
  printf '    • GLM 5.3 Flash — weatmood/glm-5.3-flash\n'
  printf '    • DeepSeek v4.1 Flash 1214 — weatmood/deepseek-v4.1-flash-1214\n'
  printf '\n%sЧто сделать дальше:%s\n' "$BOLD" "$RESET"
  printf '  1. Откройте T3 Code (папка «Программы» / Applications).\n'
  printf '  2. Перейдите в Settings → Providers и включите OpenCode, если он ещё выключен.\n'
  printf '  3. Нажмите Refresh provider status.\n'
  printf '  4. В списке моделей выберите нужную модель WeatMood.\n\n'
  printf '  Если T3 Code уже был открыт — полностью закройте его и откройте снова.\n'
  printf '  Для команды opencode в терминале откройте новую вкладку.\n'
}

main() {
  local macos_version macos_major tool tmp_base

  printf '%sT3 Quickstart%s — T3 Code + OpenCode + WeatMood\n' "$BOLD" "$RESET"
  printf '%sУстановка для macOS на Apple Silicon%s\n' "$DIM" "$RESET"

  step "Проверка системы"

  if [ "$(id -u)" -eq 0 ]; then
    fail "Не запускайте скрипт через sudo: приложения и настройки должны принадлежать вашему пользователю."
  fi

  if [ "$(uname -s)" != "Darwin" ]; then
    fail "Этот скрипт предназначен только для macOS."
  fi

  if [ "$(uname -m)" != "arm64" ]; then
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = "1" ]; then
      fail "Терминал запущен под Rosetta. Откройте Terminal без Rosetta и повторите запуск."
    fi
    fail "Нужен Mac с процессором Apple Silicon (M1/M2/M3/M4 или новее)."
  fi

  macos_version="$(sw_vers -productVersion 2>/dev/null || true)"
  macos_major="${macos_version%%.*}"
  case "$macos_major" in
    ''|*[!0-9]*) fail "Не удалось определить версию macOS." ;;
  esac
  if [ "$macos_major" -lt 13 ]; then
    fail "T3 Code требует macOS 13 или новее. Установлена macOS ${macos_version}."
  fi

  for tool in curl hdiutil ditto xattr osascript stty; do
    command -v "$tool" >/dev/null 2>&1 || fail "Не найдена системная утилита: ${tool}."
  done

  ok "macOS ${macos_version}, Apple Silicon (arm64)."

  # Фигурные скобки не дают перенаправлению stderr остаться на весь скрипт.
  if ! { exec 3<>/dev/tty; } 2>/dev/null; then
    fail "Нужен интерактивный терминал: скрипт должен запросить ключ WeatMood и базовый URL."
  fi

  tmp_base="${TMPDIR:-/tmp}"
  tmp_base="${tmp_base%/}"
  TMP_DIR="$(mktemp -d "${tmp_base}/t3-quickstart.XXXXXX")" ||
    fail "Не удалось создать временную папку."

  step "Установка T3 Code"
  install_t3code

  step "Установка OpenCode"
  install_opencode

  step "Настройка провайдера WeatMood"
  configure_weatmood

  print_summary
}

main "$@"
