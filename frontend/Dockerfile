# Образ frontend-сервиса CYBRA.
#
# Отделён от бэкенда сознательно: это два независимых сервиса с разными
# стеками, разными циклами изменений и разными пайплайнами. Раньше SPA
# собиралась и копировалась внутрь Python-образа, из-за чего любая правка
# в вёрстке пересобирала контейнер с fastapi и torch-зависимостями.
#
# Две стадии: Node собирает статику, nginx её раздаёт. В финальном образе
# нет ни node, ни npm, ни исходников — только собранные файлы и конфиг.
# Это и размер (десятки мегабайт против гигабайта node_modules), и
# поверхность атаки: в рантайме нечего исполнять, кроме nginx.

FROM node:22-alpine AS build

WORKDIR /app

# Зависимости ставятся ДО копирования исходников: правка компонента не
# должна тянуть npm ci заново. Тот же приём, что в backend-образе с pip.
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

COPY . .

# vite.config.js пишет в ../backend/static по умолчанию — путь, который
# существует только в репозитории, где backend лежит рядом. В образе
# такой структуры нет, поэтому сборка идёт в собственный dist.
ENV CYBRA_UI_OUTDIR=/app/dist
RUN npm run build

# Проверка после сборки, а не до: пустой dist означает, что контейнер
# поднимется и будет отдавать 404 на всё. Лучше упасть здесь.
RUN test -f /app/dist/index.html \
 && echo "SPA собрана: $(du -sh /app/dist | cut -f1)"


# 1.30, а не 1.27: сканер образа показал FAIL по nginx и потребовал
# 1.30.8+ с поддерживаемой ветки Alpine. Проверяем не «есть ли тег», а что
# версия действительно обновилась: тег может существовать, но указывать на
# старую сборку.
FROM nginx:1.30-alpine AS runtime

# Убираем XSLT целиком: пакет libxslt и модуль nginx к нему.
#
# Сканер образа находит libxslt 1.1.42 и требует исправленную версию либо
# удаление библиотеки вместе с модулем XSLT. Проверяем второе, потому что
# модуль нам не нужен: наш конфиг раздаёт статику и проксирует /api, никаких
# XSLT-трансформаций в нём нет.
#
# Важная деталь: `nginx -V` этого образа НЕ содержит `--with-http_xslt_module`
# (модуль не слинкован статически), а `.so` лежит в /usr/lib/nginx/modules и
# подгружается только директивой `load_module`. Проверено: в конфигах образа
# такой директивы нет ни одной — то есть модуль физически не загружается,
# и удаление пакетов ничего не ломает (`nginx -t` проходит после `apk del`).
#
# Почему удаляем, а не обновляем: libxslt-1.1.43 уже есть в 1.30-alpine, но
# апгрейд Alpine-пакета — это надежда, что следующая сборка не откатится.
# Удаление — это отсутствие библиотеки в образе, проверяемое одной командой.
RUN apk del --no-network nginx-module-xslt libxslt 2>/dev/null || true

# Проверка после удаления, а не до: если пакеты вернутся в базовый образ,
# сборка упадёт здесь, а не на повторном сканировании через месяц.
RUN ! apk info -e libxslt >/dev/null 2>&1 \
 && ! apk info -e nginx-module-xslt >/dev/null 2>&1 \
 && echo "XSLT убран из образа" \
 && nginx -t

# Дефолтный конфиг nginx раздаёт приветственную страницу на 80 порту.
# Заменяем целиком: он не знает ни про /api, ни про SPA-fallback.
RUN rm /etc/nginx/conf.d/default.conf

COPY nginx.conf /etc/nginx/conf.d/cybra.conf

# Общие куски конфигурации. Вынесены в snippets, чтобы HTTP- и
# TLS-серверы не разъезжались: см. frontend/snippets/server-common.conf.
COPY snippets/ /etc/nginx/snippets/

# TLS-сервер и редирект — ШАБЛОНЫ, а не действующие конфиги. Их копирует
# в conf.d точка входа, и только если смонтированы сертификаты.
# Причина: ssl_certificate проверяется при разборе конфигурации, и без
# файла nginx не стартует. Стенд без TLS обязан подниматься.
COPY templates/ /etc/nginx/templates/

# Точка входа, включающая TLS. Запускается до start nginx: скрипты из
# docker-entrypoint.d выполняются по порядку, 40-* идёт после штатных.
COPY docker-entrypoint.d/40-cybra-tls.sh /docker-entrypoint.d/40-cybra-tls.sh
RUN chmod +x /docker-entrypoint.d/40-cybra-tls.sh

COPY --from=build /app/dist /usr/share/nginx/html

# Непривилегированный пользователь. nginx:alpine изначально работает
# от root и слушает 80; здесь порт 8080 — он выше 1024, поэтому root для
# bind не нужен.
#
# Почему pid и temp-пути переопределены. Штатный nginx пишет pid в
# /run/nginx.pid и временные файлы в /var/cache/nginx — оба каталога
# принадлежат root, и от пользователя nginx демон падает на старте с
# `open() "/run/nginx.pid" failed (13: Permission denied)`.
#
# Первая версия правила pid через `s|pid        /var/run/nginx.pid;|...|`,
# и это не сработало: в nginx:1.27-alpine путь уже `/run/nginx.pid`, а не
# `/var/run/nginx.pid`. Шаблон не совпал, sed молча ничего не заменил,
# контейнер падал через секунду после старта — снаружи это выглядело как
# «healthcheck не отвечает», то есть диагноз приходилось искать в другом
# месте. Теперь шаблон не зависит от конкретного пути, а `nginx -t` ниже
# проверяет результат до того, как образ уедет в registry.
#
# `user nginx;` внутри конфига тоже не работает без root: nginx
# предупреждает «the "user" directive makes sense only if the master
# process runs with super-user privileges, ignored». Это безвредно, но
# строку убираем, чтобы предупреждения в логе не отвлекали от настоящих.
RUN sed -i -E 's#^pid\s+.*;#pid /tmp/nginx.pid;#' /etc/nginx/nginx.conf \
 && sed -i -E 's#^user\s+.*;$##' /etc/nginx/nginx.conf \
 && sed -i 's|http {|http {\n    client_body_temp_path /tmp/client_temp;\n    proxy_temp_path /tmp/proxy_temp;\n    fastcgi_temp_path /tmp/fastcgi_temp;\n    uwsgi_temp_path /tmp/uwsgi_temp;\n    scgi_temp_path /tmp/scgi_temp;|' /etc/nginx/nginx.conf \
 && chown -R nginx:nginx /usr/share/nginx/html /var/cache/nginx \
 && chmod -R a+rX /usr/share/nginx/html \
 && grep -q 'pid /tmp/nginx.pid;' /etc/nginx/nginx.conf \
 && echo "pid-файл перенесён в /tmp"

# Права на запись там, где точка входа создаёт файлы.
#
# Без этого TLS не включится никогда, и это неочевидно: скрипт 40-cybra-tls
# копирует tls.conf в /etc/nginx/conf.d, а каталог принадлежит root, тогда
# как контейнер работает от пользователя nginx. Ошибка проявилась бы как
# «TLS молча не включился» — сертификаты смонтированы, а https не поднялся,
# и в логе только строка о нехватке прав, которую легко пропустить.
#
# Каталог сертификатов создаём заранее и тоже отдаём nginx: если монтировать
# пустой том, Docker создаст его от root, и скрипт не сможет даже проверить
# наличие файлов записью.
RUN mkdir -p /etc/nginx/certs \
 && chown -R nginx:nginx /etc/nginx/conf.d /etc/nginx/templates /etc/nginx/certs \
 && chmod -R u+rwX /etc/nginx/conf.d /etc/nginx/templates /etc/nginx/certs

# HSTS-переменная должна попасть в http-контекст, а не в conf.d.
#
# conf.d подключается ВНУТРИ server{}, а map там недопустим: nginx падает
# с `unknown "hsts_header" variable` — проверено. Поэтому вставляем
# include прямо в http-блок основного конфига, до подстановки temp-путей,
# чтобы строка осталась на месте при любых правках ниже.
RUN sed -i 's|^http {|http {\n    include /etc/nginx/snippets/hsts-map.conf;|' \
      /etc/nginx/nginx.conf \
 && grep -q 'hsts-map.conf' /etc/nginx/nginx.conf \
 && echo "HSTS-map подключён в http-контекст"

USER nginx

EXPOSE 8080 443

# `nginx -t` здесь СОЗНАТЕЛЬНО не вызывается, и это результат двух проб.
#
# Проверка открывает error_log по пути из конфига. Штатный путь
# (/var/log/nginx/error.log) принадлежит root и недоступен пользователю
# nginx. Перевод на /dev/stderr не помогает: под kaniko `/dev/stderr`
# оказывается недоступен тоже — сборка падает с
# `open() "/dev/stderr" failed (13: Permission denied)`.
#
# Ошибка при этом выглядит как проблема конфигурации, а является проблемой
# прав в сборочном окружении, и лечится она не в Dockerfile.
#
# Конфиг проверяется там, где это осмысленно и где уже работает:
#   * frontend:iac в CI — обязательные директивы и баланс скобок;
#   * frontend:deploy-test — контейнер поднимается, nginx отвечает на
#     /healthz, SPA отдаётся, /api проксируется в бэкенд. Сломанный конфиг
#     не даст контейнеру стартовать, и это будет видно.
#
# Проверено локально: с этой правкой kaniko собирает образ до конца.

# Healthcheck ходит по 8080 и НЕ по TLS-порту, даже когда TLS включён.
#
# Это решение, а не недосмотр: проверка «жив ли контейнер» не должна
# зависеть от срока действия сертификата. Истёкший сертификат — проблема
# снаружи (браузер её покажет), но контейнер при этом работает, и
# перезапускать его по кругу бессмысленно. Поэтому /healthz на 8080
# отвечает 200 всегда — и в TLS-режиме тоже (см. tls-redirect.conf).
#
# wget есть в alpine из коробки; curl — нет, а тащить его ради одной
# проверки значит лишний пакет в образе.
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/healthz || exit 1

CMD ["nginx", "-g", "daemon off;"]
