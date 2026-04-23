### Автоматическое определение портов WireGuard из /etc/wireguard/*.conf
### Исключение этих портов при выборе порта для Shadowsocks
### Проверка: ss -tuln для обнаружения занятых портов
### Предупреждение при потенциальном конфликте

### 1. Скачать и сделать исполняемым
curl -O https://ваш-сервер/shadowsocks-install.sh
chmod +x shadowsocks-install.sh

### 2. Запустить (автовыбор порта)
sudo ./shadowsocks-install.sh

### 3. Или указать желаемый порт (если свободен)
sudo ./shadowsocks-install.sh 8388

### 4. Скопировать ss:// ссылку из вывода и импортировать в клиент

## Проверка после установки

### Статус сервиса
systemctl status shadowsocks-libev

### Проверка прослушиваемого порта
ss -tuln | grep ":$PORT"

## Логи при проблемах
journalctl -u shadowsocks-libev -f

## Проверка соединения (с клиента)
curl --socks5-hostname localhost:1080 https://ifconfig.me

## Как проверить, что автозапуск настроен корректно

### 1. Проверить статус включения автозапуска
systemctl is-enabled shadowsocks-libev
# Ожидаемый вывод: enabled

### 2. Просмотреть детали сервиса
systemctl status shadowsocks-libev

### 3. Убедиться, что сервис слушает нужный порт
ss -tuln | grep ":8000"  # замените 8000 на ваш порт

### 4. Проверить логи systemd на предмет ошибок при старте
journalctl -u shadowsocks-libev -b  # логи текущей загрузки

## Как протестировать автозапуск (безопасный способ)

### 1. Остановить сервис вручную
sudo systemctl stop shadowsocks-libev

### 2. Имитировать "старт после загрузки" (без реальной перезагрузки)
sudo systemctl start shadowsocks-libev

### 3. Проверить, что сервис запустился
sys
temctl is-active shadowsocks-libev  # должен вернуть: active

### 4. (Опционально) Полная проверка через reboot
sudo reboot
# После перезагрузки подключитесь по SSH и проверьте:
systemctl status shadowsocks-libev
