# Сканирование образов: что нашли и что сделали

> English version: [docs/IMAGE-SCAN.md](../IMAGE-SCAN.md).

Сканер образов выдал два вердикта:

| Образ | Вердикт |
|---|---|
| `cybra-frontend` | **FAIL** |
| `cybra-backend` | **PASS_WITH_CONDITIONS** |

Этот документ фиксирует, что реально было в образах, что изменено и что
недостижимо в нашем развёртывании. Каждое утверждение проверяемо командой;
команды приведены.

## Сводка

| Находка | Реальна? | Действие |
|---|---|---|
| nginx 1.27.5 устарел | **да** | обновлён до **1.30.8** |
| libxslt присутствует | **да** | пакет и модуль XSLT **удалены** |
| один handle libcurl с Digest | нет | `curl` **убран из образа** |
| агрегаты OpenSSL / curl не раскрыты | да | версии раскрыты, curl удалён |
| CVE-2026-109518 в apt 3.0.4 | уже исправлено | делать нечего |
| CVE-2026-123007 (HTTP/2) | **недостижимо** | HTTP/2 не включён |
| CVE-2026-42945 (rewrite) | **недостижимо** | `rewrite` отсутствует |
| CVE-2026-125350 (Chromium) | **неприменимо** | Chromium в образах нет |

## Frontend

### nginx 1.27.5 → 1.30.8

`frontend/Dockerfile` фиксировал `nginx:1.27-alpine`. Базовый образ заменён
на `nginx:1.30-alpine`.

**Почему проверять нужно было версию, а не только тег.** Dockerfile правит
`/etc/nginx/nginx.conf` через `sed`: переносит `pid` в `/tmp`, комментирует
`user`, переводит временные пути. Если в новой версии пути изменятся, `sed`
не совпадёт ни с чем и **ничего не скажет** — контейнер умрёт через секунду
после старта, а снаружи это выглядит как «healthcheck не отвечает». С `pid`
такое уже случалось.

Проверено до обновления: в `nginx:1.30-alpine` те же строки
(`user  nginx;`, `pid        /run/nginx.pid;`, `http {`), подстановки
сработают. Защита `grep -q 'pid /tmp/nginx.pid;'` в Dockerfile уронит сборку,
если `sed` однажды перестанет совпадать.

```
docker run --rm cybra-frontend:latest nginx -v
# nginx version: nginx/1.30.8
```

### libxslt и модуль XSLT — удалены

Сканер был прав: `libxslt-1.1.42-r2` и `nginx-module-xslt-1.27.5-r1`
действительно присутствовали.

```
docker run --rm nginx:1.27-alpine apk info -v | grep xslt
# libxslt-1.1.42-r2
# nginx-module-xslt-1.27.5-r1
```

**Использовался ли модуль?** Нет. `nginx -V` в Alpine-образе **не содержит**
`--with-http_xslt_module` — модуль не слинкован статически. Он поставляется
как `.so` в `/usr/lib/nginx/modules` и подгружается только директивой
`load_module`. Такой директивы в конфигах образа нет ни одной, а наш
`nginx.conf` XSLT не использует.

Раз модуль не использовался, пакет удалён, а не обновлён:

```dockerfile
RUN apk del --no-network nginx-module-xslt libxslt
```

**Почему удаление, а не повышение версии.** Апгрейд Alpine-пакета — это
надежда, что следующая базовая сборка его не откатит. Удаление — это
отсутствие библиотеки, проверяемое одной командой. Dockerfile уронит сборку,
если пакеты вернутся.

Проверено на собранном образе:

```
docker run --rm cybra-frontend:latest apk info -e libxslt
# libxslt ОТСУТСТВУЕТ
docker run --rm cybra-frontend:latest nginx -t
# syntax is ok, test is successful
```

### CVE-2026-123007 (HTTP/2) — недостижимо

`nginx -V` базового образа содержит `--with-http_v2_module`, но модуль лишь
скомпилирован; он ничего не делает, пока `listen` не включит его.

```nginx
listen 8080;          # не "listen 8080 http2;"
listen [::]:8080;
```

Слова `http2` в `frontend/nginx.conf` нет. На стороне бэкенда мы говорим по
HTTP/1.1 явно (`proxy_http_version 1.1`). Пути к HTTP/2 нет ни в одну, ни в
другую сторону.

### CVE-2026-42945 (rewrite) — недостижимо

```
grep -c "rewrite" frontend/nginx.conf
# 0
```

Ни одной директивы `rewrite`. Обработка путей идёт через `try_files` — это
другой механизм, он не проходит через rewrite-фазу.

## Backend

### Агрегаты раскрыты

Сканер не мог разложить вердикт, потому что видит пакет, а не версию.
Фактические версии в образе (Debian 13.8, база `python:3.12-slim`):

| Пакет | Версия |
|---|---|
| `libssl3t64` | 3.5.9-1~deb13u1 |
| `openssl` | 3.5.9-1~deb13u1 |
| `ca-certificates` | 20250419+deb13u1 |

```
docker run --rm cybra-backend:latest sh -c \
  'dpkg-query -W -f="${Package} ${Version}\n" libssl3t64 openssl ca-certificates'
```

### CVE-2026-11856 (libcurl с Digest) — компонент убран

Условие требовало подтвердить, что приложение не переиспользует один handle
libcurl с Digest-аутентификацией между разными origin.

**Приложение не использует libcurl вообще.** HTTP в бэкенде идёт через
`httpx` и `urllib` на Python. Единственным потребителем `curl` в образе был
healthcheck:

```dockerfile
HEALTHCHECK ... CMD curl -fsS http://127.0.0.1:8000/api/v1/health
```

Это запрос `GET` к одному origin, без авторизации и без переиспользования
handle. Условие недостижимо по конструкции.

**Но вместо рассуждения о том, как он используется, компонент удалён.**
`curl` больше не устанавливается, `libcurl` в образе отсутствует:

```
docker run --rm cybra-backend:latest dpkg -l | grep -c libcurl
# 0
```

Healthcheck переведён на стандартную библиотеку Python:

```dockerfile
HEALTHCHECK ... CMD python -c "import sys,urllib.request; sys.exit(0 if \
  urllib.request.urlopen('http://127.0.0.1:8000/api/v1/health', timeout=4).status == 200 else 1)"
```

Проверено: контейнер поднимается, healthcheck доходит до `healthy` в пределах
grace-периода, `/api/v1/health` отвечает `{"status":"ok"}`.

**Цена.** `docker exec … curl` для отладки недоступен. Взамен вопрос закрыт
отсутствием компонента, а не рассуждением о его использовании.

### CVE-2026-109518 (apt 3.0.4) — уже исправлено

Отчёт говорит это сам: установленный `apt` уже содержит исправление.
Делать нечего.

### CVE-2026-125350 (Chromium, в CISA KEV) — неприменимо

Chromium отсутствует в обоих образах. Фронтенд — это `nginx`, бэкенд —
Python. Браузера в рантайме нет.

## Что сканер не видел

Отчёт признаёт это сам:

> «Конфигурация NGINX и схема доступа отсутствуют, поэтому 1 Critical и
> 10 High — приоритеты устранения, достижимость в вашем развёртывании пока
> не подтверждена.»

Именно поэтому большинство находок выше оказываются недостижимыми. Сканер
разбирал только слои пакетов. Для анализа достижимости ему нужен был конфиг,
которого у него не было.

## Проверено после правок

```
docker build -t cybra-frontend:scan-test frontend/
docker build -f docker/Dockerfile -t cybra-backend:scan-test .

# frontend
docker run --rm cybra-frontend:scan-test nginx -v          # nginx/1.30.8
docker run --rm cybra-frontend:scan-test apk info -e libxslt  # отсутствует
docker run --rm cybra-frontend:scan-test nginx -t          # ok
docker run -d --name t -p 18080:8080 cybra-frontend:scan-test
# /healthz → ok, SPA отдаётся

# backend
docker run --rm cybra-backend:scan-test dpkg -l | grep -c curl   # 0
docker run -d --name b cybra-backend:scan-test
docker inspect --format '{{.State.Health.Status}}' b             # healthy
```

Оба образа собираются, поднимаются и проходят healthcheck.
