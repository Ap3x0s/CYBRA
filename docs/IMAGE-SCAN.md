# Image scan: what was found and what was done

> Русская версия: [docs/ru/IMAGE-SCAN.md](ru/IMAGE-SCAN.md).

The image scanner returned two verdicts:

| Image | Verdict |
|---|---|
| `cybra-frontend` | **FAIL** |
| `cybra-backend` | **PASS_WITH_CONDITIONS** |

This document records what was actually present in the images, what was
changed, and what is not reachable in our deployment. Every claim below is
verifiable by a command; the commands are given.

## Summary

| Finding | Real? | Action |
|---|---|---|
| nginx 1.27.5 is outdated | **yes** | upgraded to **1.30.8** |
| libxslt is present | **yes** | package and XSLT module **removed** |
| uses one libcurl handle with Digest | no | `curl` **removed from the image** |
| OpenSSL / curl aggregates not expanded | yes | versions expanded, curl gone |
| CVE-2026-109518 in apt 3.0.4 | already fixed | nothing to do |
| CVE-2026-123007 (HTTP/2) | **not reachable** | HTTP/2 is not enabled |
| CVE-2026-42945 (rewrite) | **not reachable** | there is no `rewrite` |
| CVE-2026-125350 (Chromium) | **not applicable** | Chromium is not in the images |

## Frontend

### nginx 1.27.5 → 1.30.8

`frontend/Dockerfile` pinned `nginx:1.27-alpine`. The base image has been
changed to `nginx:1.30-alpine`.

**Why the version had to be checked, not just the tag.** The Dockerfile edits
`/etc/nginx/nginx.conf` with `sed`: it moves `pid` to `/tmp`, comments out
`user`, and redirects the temp paths. If the paths in a new version change,
`sed` matches nothing and says nothing — the container then dies a second
after start, which looks like "the healthcheck is not responding". This
already happened once with `pid`.

Checked before the upgrade: `nginx:1.30-alpine` has the same lines
(`user  nginx;`, `pid        /run/nginx.pid;`, `http {`), so the substitutions
work. A `grep -q 'pid /tmp/nginx.pid;'` guard is in the Dockerfile and will
fail the build if `sed` ever stops matching.

```
docker run --rm cybra-frontend:latest nginx -v
# nginx version: nginx/1.30.8
```

### libxslt and the XSLT module — removed

The scanner was right: `libxslt-1.1.42-r2` and `nginx-module-xslt-1.27.5-r1`
were both present in the image.

```
docker run --rm nginx:1.27-alpine apk info -v | grep xslt
# libxslt-1.1.42-r2
# nginx-module-xslt-1.27.5-r1
```

**Was the module actually in use?** No. `nginx -V` in the Alpine image does
not contain `--with-http_xslt_module` — the module is not linked statically.
It is shipped as a `.so` in `/usr/lib/nginx/modules` and is loaded only by a
`load_module` directive. There is no such directive anywhere in the image
configs, and our `nginx.conf` uses no XSLT.

Since the module was not used, the package was removed rather than upgraded:

```dockerfile
RUN apk del --no-network nginx-module-xslt libxslt
```

**Why removal and not a version bump.** Upgrading an Alpine package is a hope
that the next base image does not roll it back. Removal is the absence of the
library, verifiable with one command. The Dockerfile fails the build if the
packages ever come back.

Verified on the built image:

```
docker run --rm cybra-frontend:latest apk info -e libxslt
# libxslt ОТСУТСТВУЕТ
docker run --rm cybra-frontend:latest nginx -t
# syntax is ok, test is successful
```

### CVE-2026-123007 (HTTP/2) — not reachable

`nginx -V` in the base image has `--with-http_v2_module`, but the module is
only compiled in; it does nothing until a `listen` directive enables it.

```nginx
listen 8080;          # not "listen 8080 http2;"
listen [::]:8080;
```

No `http2` appears in `frontend/nginx.conf`. On the upstream side we speak
HTTP/1.1 explicitly (`proxy_http_version 1.1`). There is no HTTP/2 path, in
either direction.

### CVE-2026-42945 (rewrite) — not reachable

```
grep -c "rewrite" frontend/nginx.conf
# 0
```

There is not a single `rewrite` directive. Path handling uses `try_files`,
which is a different mechanism and does not go through the rewrite phase.

## Backend

### Aggregates expanded

The scanner could not decompose the verdict because it sees the package, not
the version. Actual versions in the image (Debian 13.8, base
`python:3.12-slim`):

| Package | Version |
|---|---|
| `libssl3t64` | 3.5.9-1~deb13u1 |
| `openssl` | 3.5.9-1~deb13u1 |
| `ca-certificates` | 20250419+deb13u1 |

```
docker run --rm cybra-backend:latest sh -c \
  'dpkg-query -W -f="${Package} ${Version}\n" libssl3t64 openssl ca-certificates'
```

### CVE-2026-11856 (libcurl with Digest) — component removed

The condition required confirming that the application does not reuse a single
libcurl handle with Digest authentication across different origins.

**The application does not use libcurl at all.** HTTP in the backend goes
through `httpx` and `urllib` on Python. The only consumer of `curl` in the
image was the healthcheck:

```dockerfile
HEALTHCHECK ... CMD curl -fsS http://127.0.0.1:8000/api/v1/health
```

That request is a plain `GET` to a single origin, without authentication and
without reusing a handle. The condition was unreachable by construction.

**However, rather than argue about how it is used, the component was
removed.** `curl` is no longer installed, so `libcurl` is absent from the
image:

```
docker run --rm cybra-backend:latest dpkg -l | grep -c libcurl
# 0
```

The healthcheck now uses the Python standard library:

```dockerfile
HEALTHCHECK ... CMD python -c "import sys,urllib.request; sys.exit(0 if \
  urllib.request.urlopen('http://127.0.0.1:8000/api/v1/health', timeout=4).status == 200 else 1)"
```

Verified: the container starts, the healthcheck reaches `healthy` within the
grace period, `/api/v1/health` returns `{"status":"ok"}`.

**Cost.** `docker exec … curl` is no longer available for debugging. In
exchange, the question is closed by the absence of the component rather than by
an argument about its usage.

### CVE-2026-109518 (apt 3.0.4) — already fixed

The report states this itself: the installed `apt` already contains the fix.
Nothing to do.

### CVE-2026-125350 (Chromium, in CISA KEV) — not applicable

Chromium is not present in either image. The frontend runs `nginx`, the
backend runs Python. There is no browser in the runtime.

## What the scanner did not see

The report notes this itself:

> "The NGINX configuration and the access scheme are missing, therefore
> 1 Critical and 10 High are remediation priorities, reachability in your
> deployment is not confirmed."

That is why most of the findings above turn out to be unreachable. The scanner
analysed package layers only. The reachability analysis required the config,
which it did not have.

## Verified after the fixes

Both images were built from the fixed Dockerfiles, started, and checked.

```
docker build -t cybra-frontend:local frontend/
docker build -f docker/Dockerfile -t cybra-backend:local .
```

### Frontend

| Requirement | Check | Result |
|---|---|---|
| nginx 1.30.8+ | `nginx -v` | **nginx/1.30.8** |
| libxslt removed | `apk info -e libxslt` | absent |
| XSLT module removed | `apk info -e nginx-module-xslt` | absent |
| XSLT `.so` removed | `ls /usr/lib/nginx/modules/*xslt*` | absent |
| config still valid | `nginx -t` | ok |

### Backend

| Requirement | Check | Result |
|---|---|---|
| libcurl expanded or removed | `dpkg -l \| grep -c curl` | **0** |
| OpenSSL version expanded | `dpkg-query -W libssl3t64` | **3.5.9-1~deb13u1** |
| apt (CVE-2026-109518) | `dpkg-query -W apt` | **3.0.4**, fix present |

### HTTP/2 — tested, not only read from config

Static analysis said no `http2`. This was confirmed on a live pair of
containers joined by a network, with `curl` asking for it explicitly:

| Test | Command | Result |
|---|---|---|
| negotiation | `curl --http2` | **HTTP/1.1** — server stayed on 1.1 |
| `Upgrade: h2c` header | `curl -H 'Upgrade: h2c'` | `HTTP/1.1 200 OK`, no upgrade |
| forced prior knowledge | `curl --http2-prior-knowledge` | **code 000** — connection rejected |
| config | `grep -c http2` | **0** |

The server does not speak HTTP/2, and forcing it fails. CVE-2026-123007 needs
an HTTP/2 code path that does not exist here.

### rewrite — tested

```
docker exec h2-frontend grep -c rewrite /etc/nginx/conf.d/cybra.conf   # 0
```

Path handling was exercised too, because a rewrite bug would show up as a
wrong path: `/api/v1/health` through the proxy returned **200**, and
`/runs/123` (SPA fallback) returned **200**. Routing works through
`try_files`, which does not enter the rewrite phase.

### Proxy still works after all changes

```
curl http://h2-frontend:8080/api/v1/health   → 200
curl http://h2-frontend:8080/runs/123        → 200
```

This matters more than any single package check: the image was rebuilt twice
(nginx bump, XSLT removal) and the two services still talk to each other.

