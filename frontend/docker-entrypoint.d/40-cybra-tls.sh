#!/bin/sh
# Включить TLS, если смонтированы сертификаты.
#
# Зачем скрипт, а не безусловный server-блок: nginx проверяет
# ssl_certificate при разборе конфигурации, и без файла не стартует —
# с ошибкой `cannot load certificate`. Образ обязан подниматься и без
# TLS (dev, CI, стенд без домена), поэтому блок TLS появляется только
# вместе с сертификатами.
#
# Где проверяем: на старте контейнера. Сертификаты монтируются томом,
# их нет ни в образе, ни в репозитории, так что при сборке проверить
# нечего.
#
# Коды выхода: скрипт обязан завершаться успешно в любом случае. Если
# он упадёт, entrypoint nginx остановится, и контейнер не поднимется
# вовсе — то есть отсутствие сертификата превратится в отказ сервиса.
# Ошибку в самом конфиге поймает `nginx -t` ниже.
set -eu

CERT_DIR="${CYBRA_TLS_CERT_DIR:-/etc/nginx/certs}"
CERT="${CERT_DIR}/fullchain.pem"
KEY="${CERT_DIR}/privkey.pem"
TEMPLATES=/etc/nginx/templates
CONFD=/etc/nginx/conf.d

echo "== CYBRA: проверка TLS =="
echo "   каталог сертификатов: ${CERT_DIR}"

if [ "${CYBRA_TLS_ENABLED:-auto}" = "0" ]; then
    echo "   CYBRA_TLS_ENABLED=0 — TLS выключен принудительно"
    rm -f "${CONFD}/tls.conf" "${CONFD}/tls-redirect.conf"
    exit 0
fi

if [ ! -f "${CERT}" ] || [ ! -f "${KEY}" ]; then
    echo "   сертификатов нет — работаем только по HTTP (8080)"
    echo "   чтобы включить TLS, смонтируйте fullchain.pem и privkey.pem"
    rm -f "${CONFD}/tls.conf" "${CONFD}/tls-redirect.conf"
    exit 0
fi

echo "   найдены: ${CERT}"
echo "            ${KEY}"

# Читаемость ключа проверяем ДО nginx -t, потому что ошибка nginx на
# этот случай выглядит как «cannot load certificate key ... Permission
# denied» без указания, что именно не так: права нормальные, файл на
# месте, а контейнер не стартует.
#
# Причина: контейнер работает от непривилегированного пользователя
# (uid 101), а приватный ключ на хосте почти всегда 600 и принадлежит
# root. Docker сохраняет владельца файла, поэтому внутрь uid 101 его не
# прочитает.
if [ ! -r "${KEY}" ]; then
    echo "   ОШИБКА: ключ ${KEY} не читается пользователем контейнера"
    echo "   uid контейнера: $(id -u), владелец файла: $(ls -ln "${KEY}" | awk '{print $3":"$4}')"
    echo "   Решение: compose-сервис tls-init копирует сертификаты в том"
    echo "   с нужным владельцем. Если монтируете каталог напрямую, ключ"
    echo "   должен быть читаем uid $(id -u):"
    echo "     chown $(id -u) <путь>/privkey.pem && chmod 600 <путь>/privkey.pem"
    exit 1
fi

cp "${TEMPLATES}/tls.conf" "${CONFD}/tls.conf"
echo "   TLS включён: https://<host>:443"

# Редирект с HTTP включается отдельным флагом, а не вместе с TLS.
# Причина: обратный прокси или балансировщик заказчика может сам
# терминировать TLS и ходить внутрь по http. Принудительный редирект в
# этом случае дал бы цикл переадресации.
if [ "${CYBRA_FORCE_HTTPS:-0}" = "1" ]; then
    # Основной server-блок на 8080 убираем: два блока с server_name _ на
    # одном порту дают «conflicting server name», и запрос достаётся
    # случайному. Health остаётся в редиректе.
    mv "${CONFD}/cybra.conf" "${CONFD}/cybra.conf.off" 2>/dev/null || true
    cp "${TEMPLATES}/tls-redirect.conf" "${CONFD}/tls-redirect.conf"
    echo "   CYBRA_FORCE_HTTPS=1: http:// → https:// (кроме /healthz)"
fi

# Проверка ДО запуска nginx: сломанный сертификат или конфиг должен
# ронять контейнер здесь, с понятным сообщением, а не в рестарт-цикле.
if nginx -t 2>&1; then
    echo "   конфигурация корректна"
else
    echo "   ОШИБКА конфигурации nginx — см. вывод выше"
    exit 1
fi
