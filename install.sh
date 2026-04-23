#!/bin/bash
#==============================================================================
# Shadowsocks-libev Installer for VPS (WireGuard Compatible)
# Установка только Shadowsocks с учётом существующего WireGuard сервера
#==============================================================================

set -euo pipefail  # Строгий режим: выход при ошибке, необъявленных переменных, ошибках в пайпах

#------------------------------------------------------------------------------
# 🎨 Цветовая палитра для вывода
#------------------------------------------------------------------------------
declare -A COLOR=(
    [reset]='\033[0m'
    [bold]='\033[1m'
    [red]='\033[0;31m'
    [green]='\033[0;32m'
    [yellow]='\033[0;33m'
    [blue]='\033[0;34m'
    [cyan]='\033[0;36m'
    [magenta]='\033[0;35m'
)

#------------------------------------------------------------------------------
# ⚙️ Настройки по умолчанию
#------------------------------------------------------------------------------
readonly SS_CONFIG_DIR="/etc/shadowsocks-libev"
readonly SS_CONFIG_FILE="${SS_CONFIG_DIR}/config.json"
readonly ENCRYPTION_METHOD="chacha20-ietf-poly1305"
readonly WG_CONFIG_DIR="/etc/wireguard"
readonly WG_DEFAULT_PORT="51820"

# Автоопределение внешнего IP (через маршрут к публичному DNS)
get_external_ip() {
    ip -4 -o route get to 8.8.8.8 2>/dev/null | grep -oP 'src \K[\d.]+' | head -1 || \
    curl -s -4 ifconfig.me || \
    echo "127.0.0.1"
}

# 🔐 Генерация криптографически стойкого пароля (32 символа: a-z, A-Z, 0-9)
generate_secure_password() {
    openssl rand -base64 32 | tr -dc 'a-zA-Z0-9' | head -c 32
}

# 🔍 Проверка, занят ли порт (TCP)
is_port_busy() {
    local port=$1
    ss -tuln 2>/dev/null | grep -qE ":${port}\s" && return 0 || return 1
}

# 🔍 Получение портов, используемых WireGuard
get_wireguard_ports() {
    local ports=()
    if [[ -d "$WG_CONFIG_DIR" ]]; then
        while IFS= read -r conf; do
            [[ -f "$conf" ]] || continue
            local wg_port
            wg_port=$(grep -E '^ListenPort\s*=' "$conf" 2>/dev/null | awk '{print $3}' || echo "$WG_DEFAULT_PORT")
            [[ -n "$wg_port" ]] && ports+=("$wg_port")
        done < <(find "$WG_CONFIG_DIR" -maxdepth 1 -name "*.conf" 2>/dev/null)
    fi
    # Добавляем дефолтный порт если список пуст
    [[ ${#ports[@]} -eq 0 ]] && ports+=("$WG_DEFAULT_PORT")
    echo "${ports[@]}"
}

# 🔍 Поиск свободного порта (начиная с указанного)
find_available_port() {
    local start_port=${1:-8000}
    local port=$start_port
    local wg_ports=($(get_wireguard_ports))
    local max_attempts=100
    local attempts=0

    while [[ $attempts -lt $max_attempts ]]; do
        # Пропускаем порты WireGuard
        if printf '%s\n' "${wg_ports[@]}" | grep -qx "$port"; then
            ((port++)) && ((attempts++)) && continue
        fi
        # Проверяем занятость порта
        if ! is_port_busy "$port"; then
            echo "$port"
            return 0
        fi
        ((port++)) && ((attempts++))
    done
    echo -e "${COLOR[red]}[ERROR] Не удалось найти свободный порт после $max_attempts попыток${COLOR[reset]}" >&2
    return 1
}

#------------------------------------------------------------------------------
# 📦 Установка зависимостей по дистрибутиву
#------------------------------------------------------------------------------
install_dependencies() {
    echo -e "${COLOR[cyan]}[INFO] Проверка дистрибутива и установка зависимостей...${COLOR[reset]}"
    
    if [[ -f "/etc/debian_version" ]]; then
        echo -e "${COLOR[blue]}[DEBIAN/UBUNTU] Обновление пакетов...${COLOR[reset]}"
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        echo -e "${COLOR[green]}[OK] Установка shadowsocks-libev...${COLOR[reset]}"
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq shadowsocks-libev ufw > /dev/null
        echo -e "${COLOR[green]}[OK] Зависимости установлены${COLOR[reset]}"
        
    elif [[ -f "/etc/redhat-release" ]] || [[ -f "/etc/centos-release" ]]; then
        echo -e "${COLOR[blue]}[CENTOS/RHEL] Настройка репозиториев...${COLOR[reset]}"
        yum install -y -q epel-release > /dev/null 2>&1 || true
        yum install -y -q shadowsocks-libev bind-utils firewalld > /dev/null 2>&1
        echo -e "${COLOR[green]}[OK] Зависимости установлены${COLOR[reset]}"
        
    else
        echo -e "${COLOR[red]}[ERROR] Неподдерживаемая ОС${COLOR[reset]}" >&2
        echo -e "${COLOR[yellow]}Поддерживаются: Debian 10+, Ubuntu 18.04+, CentOS 7+${COLOR[reset]}"
        exit 1
    fi
}

#------------------------------------------------------------------------------
# 🔥 Настройка фаервола
#------------------------------------------------------------------------------
configure_firewall() {
    local port=$1
    echo -e "${COLOR[cyan]}[INFO] Настройка фаервола для порта $port...${COLOR[reset]}"
    
    if command -v ufw &>/dev/null && ufw status | grep -q "Status: active"; then
        echo -e "${COLOR[blue]}[UFW] Открытие TCP-порта $port...${COLOR[reset]}"
        ufw allow "$port"/tcp > /dev/null 2>&1 || true
        echo -e "${COLOR[green]}[OK] Правило UFW добавлено${COLOR[reset]}"
    fi
    
    if command -v firewall-cmd &>/dev/null && systemctl is-active firewalld &>/dev/null; then
        echo -e "${COLOR[blue]}[FIREWALLD] Открытие TCP-порта $port...${COLOR[reset]}"
        firewall-cmd --zone=public --permanent --add-port="$port"/tcp > /dev/null 2>&1 || true
        firewall-cmd --reload > /dev/null 2>&1 || true
        echo -e "${COLOR[green]}[OK] Правило firewalld добавлено${COLOR[reset]}"
    fi
    
    # Примечание: Если используется iptables напрямую — правила не трогаем,
    # чтобы не конфликтовать с WireGuard
}

#------------------------------------------------------------------------------
# ⚙️ Создание конфигурации Shadowsocks
#------------------------------------------------------------------------------
create_config() {
    local config_file=$1
    local port=$2
    local password=$3
    
    echo -e "${COLOR[cyan]}[INFO] Создание конфигурации...${COLOR[reset]}"
    
    mkdir -p "$(dirname "$config_file")"
    
    cat > "$config_file" <<EOF
{
    "server": "0.0.0.0",
    "server_port": ${port},
    "local_address": "127.0.0.1",
    "local_port": 1080,
    "password": "${password}",
    "timeout": 300,
    "method": "${ENCRYPTION_METHOD}",
    "fast_open": true,
    "reuse_port": true,
    "workers": 2,
    "nameserver": "8.8.8.8",
    "mode": "tcp_and_udp"
}
EOF
    chmod 600 "$config_file"
    echo -e "${COLOR[green]}[OK] Конфигурация сохранена: ${config_file}${COLOR[reset]}"
}

#------------------------------------------------------------------------------
# 🚀 Запуск и включение сервиса
#------------------------------------------------------------------------------
start_service() {
    echo -e "${COLOR[cyan]}[INFO] Запуск сервиса shadowsocks-libev...${COLOR[reset]}"
    
    # Перезагружаем systemd на всякий случай
    systemctl daemon-reload > /dev/null 2>&1 || true
    
    # Включаем автозапуск и перезапускаем сервис
    systemctl enable shadowsocks-libev > /dev/null 2>&1
    systemctl restart shadowsocks-libev > /dev/null 2>&1
    
    # Проверка статуса
    if systemctl is-active --quiet shadowsocks-libev; then
        echo -e "${COLOR[green]}[OK] Сервис запущен и работает${COLOR[reset]}"
    else
        echo -e "${COLOR[yellow]}[WARN] Сервис не активен. Проверьте логи:${COLOR[reset]}"
        echo -e "${COLOR[magenta]}  journalctl -u shadowsocks-libev -n 20${COLOR[reset]}"
        return 1
    fi
}

#------------------------------------------------------------------------------
# 📋 Вывод итоговой информации (минималистичный)
#------------------------------------------------------------------------------
show_result() {
    local ip=$1
    local port=$2
    local password=$3
    
    echo
    echo -e "${COLOR[bold]}${COLOR[green]}═══════════════════════════════════════${COLOR[reset]}"
    echo -e "${COLOR[bold]}${COLOR[cyan]}  Shadowsocks успешно установлен${COLOR[reset]}"
    echo -e "${COLOR[bold]}${COLOR[green]}═══════════════════════════════════════${COLOR[reset]}"
    echo
    echo -e "${COLOR[yellow]}🔹 IP-адрес:${COLOR[reset]}   ${COLOR[bold]}${ip}${COLOR[reset]}"
    echo -e "${COLOR[yellow]}🔹 Порт:${COLOR[reset]}       ${COLOR[bold]}${port}${COLOR[reset]}"
    echo -e "${COLOR[yellow]}🔹 Пароль:${COLOR[reset]}     ${COLOR[bold]}${password}${COLOR[reset]}"
    echo -e "${COLOR[yellow]}🔹 Шифрование:${COLOR[reset]} ${COLOR[bold]}${ENCRYPTION_METHOD}${COLOR[reset]}"
    echo
    echo -e "${COLOR[cyan]}📋 ss:// ссылка для импорта:${COLOR[reset]}"
    
    # Генерация ss:// ссылки (метод:пароль в base64)
    local auth_hash
    auth_hash=$(echo -n "${ENCRYPTION_METHOD}:${password}" | base64 -w0)
    echo -e "${COLOR[bold]}ss://${auth_hash}@${ip}:${port}${COLOR[reset]}"
    echo
    echo -e "${COLOR[green]}═══════════════════════════════════════${COLOR[reset]}"
    echo -e "${COLOR[yellow]}💡 Совет: Сохраните данные в надёжное место${COLOR[reset]}"
    echo
}

#------------------------------------------------------------------------------
# 🧹 Проверка конфликтов с WireGuard
#------------------------------------------------------------------------------
check_wireguard_conflict() {
    echo -e "${COLOR[cyan]}[INFO] Проверка совместимости с WireGuard...${COLOR[reset]}"
    
    if [[ ! -d "$WG_CONFIG_DIR" ]]; then
        echo -e "${COLOR[yellow]}[WARN] Каталог WireGuard не найден: $WG_CONFIG_DIR${COLOR[reset]}"
        echo -e "${COLOR[yellow]}       Убедитесь, что порты не пересекаются вручную${COLOR[reset]}"
        return 0
    fi
    
    local wg_ports=($(get_wireguard_ports))
    echo -e "${COLOR[blue]}[WG] Обнаружены порты WireGuard: ${COLOR[bold]}${wg_ports[*]}${COLOR[reset]}"
    
    # Предупреждение если выбранный порт совпадает
    if [[ -n "${PORT:-}" ]] && printf '%s\n' "${wg_ports[@]}" | grep -qx "$PORT"; then
        echo -e "${COLOR[red]}[ERROR] Порт $PORT используется WireGuard!${COLOR[reset]}"
        echo -e "${COLOR[yellow]}[INFO] Будет выбран альтернативный порт${COLOR[reset]}"
        unset PORT
    fi
}

#------------------------------------------------------------------------------
# 🎯 Основная функция
#------------------------------------------------------------------------------
main() {
    echo -e "${COLOR[bold]}${COLOR[magenta]}╔═══════════════════════════════════════╗${COLOR[reset]}"
    echo -e "${COLOR[bold]}${COLOR[magenta]}║  Shadowsocks Installer (WG-Safe)    ║${COLOR[reset]}"
    echo -e "${COLOR[bold]}${COLOR[magenta]}╚═══════════════════════════════════════╝${COLOR[reset]}"
    echo

    # Проверка прав root
    if [[ $EUID -ne 0 ]]; then
        echo -e "${COLOR[red]}[ERROR] Требуется запуск от root${COLOR[reset]}" >&2
        exit 1
    fi

    # Инициализация параметров
    echo -e "${COLOR[cyan]}[INFO] Инициализация параметров...${COLOR[reset]}"
    
    # Порт: из аргумента ИЛИ автоподбор с учётом WireGuard
    if [[ -n "${1:-}" ]] && [[ "$1" =~ ^[0-9]+$ ]]; then
        PORT="$1"
        if is_port_busy "$PORT"; then
            echo -e "${COLOR[yellow]}[WARN] Порт $PORT занят, ищем альтернативу...${COLOR[reset]}"
            PORT=$(find_available_port "$PORT")
        fi
    else
        PORT=$(find_available_port 8000)
    fi
    echo -e "${COLOR[green]}[OK] Выбран порт: ${COLOR[bold]}$PORT${COLOR[reset]}"

    # Проверка конфликтов с WireGuard
    check_wireguard_conflict

    # Генерация пароля
    echo -e "${COLOR[cyan]}[INFO] Генерация безопасного пароля...${COLOR[reset]}"
    PASSWORD=$(generate_secure_password)
    echo -e "${COLOR[green]}[OK] Пароль сгенерирован${COLOR[reset]}"

    # Внешний IP
    SERVER_IP=$(get_external_ip)
    echo -e "${COLOR[green]}[OK] Определён внешний IP: ${COLOR[bold]}$SERVER_IP${COLOR[reset]}"

    # Установка
    install_dependencies
    
    # Настройка фаервола
    configure_firewall "$PORT"
    
    # Создание конфига
    create_config "$SS_CONFIG_FILE" "$PORT" "$PASSWORD"
    
    # Запуск сервиса
    start_service
    
    # Итоговый вывод
    show_result "$SERVER_IP" "$PORT" "$PASSWORD"

    echo -e "${COLOR[cyan]}[DONE] Установка завершена.${COLOR[reset]}"
}

# Запуск
main "$@"
