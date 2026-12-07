# Offline installation

Servers inside a customer's network have no internet access. This page
describes how to install the heavy benchmarks — garak, PyRIT, AgentDojo,
BIPIA, promptfoo — on such a machine.

The application itself, its datasets and the dashboard image need no internet.
Only these five tools do.

The *images* need no internet, but getting them onto the box does. `docker pull`
cannot reach Docker Hub from an isolated network, so they travel as tars. There
are **two** images — backend and frontend:

```bash
# on a machine with internet
docker pull ap3x0/cybra-backend:latest
docker pull ap3x0/cybra-frontend:latest
docker save ap3x0/cybra-backend:latest ap3x0/cybra-frontend:latest \
  -o cybra-images.tar

# on the air-gapped host
docker load -i cybra-images.tar
```

**Why the tag is spelled out.** `docker save` with a bare name (`ap3x0/cybra-frontend`)
stores **every** tag of that repository: verified — the tar came out at 50 MB
and `docker load` reported four tags. With an explicit tag
(`ap3x0/cybra-frontend:32c17ce`) only that one image goes in: 29 MB, one tag.

Both forms work, so this is not a correctness issue but a size and clarity one.
On an air-gapped medium every megabyte counts, and a tar with four images makes
"what exactly did we deliver" ambiguous. Write the tag explicitly.

**This applies to `latest` too.** If `infra/releases/*.yml` pins a digest, save
**that** image, otherwise the stand receives something other than what was
verified.

### Updating a stand that is already deployed

The order matters: a new image cannot be "topped up", it must be replaced as a
whole.

```bash
# on a machine with internet: take the images of a specific build, not latest
docker pull ap3x0/cybra-frontend:32c17ce
docker save ap3x0/cybra-frontend:32c17ce -o frontend-32c17ce.tar

# on the air-gapped host
docker load -i frontend-32c17ce.tar
cd /opt/cybra/<env>
# put the new tag or digest into .env, then:
docker compose -p cybra-<env> --env-file .env -f compose.yaml pull
docker compose -p cybra-<env> --env-file .env -f compose.yaml up -d
```

**Verify that the new version actually took effect** — from the container, not
from the log:

```bash
docker compose -p cybra-<env> exec frontend nginx -v
# expect: nginx/1.30.8

docker compose -p cybra-<env> exec frontend apk info -e libxslt
# expect: empty (package removed)

docker compose -p cybra-<env> exec frontend apk info -e nginx-module-xslt
# expect: empty
```

Both tars go on the same medium as the bundle. Keycloak, if the stand uses
corporate sign-in, is **not** part of this: it is the customer's own service
and is already running inside their network.

See [DEPLOYMENT.md](DEPLOYMENT.md#what-is-not-in-the-image) for what is and is
not inside the images.

## How it works

You build a bundle once on a machine **with** internet, carry it over, and
install from it. Two environment facts decide what the bundle must contain:

| Fact | Why it matters |
|------|----------------|
| Target OS | Wheels for Windows will not install on Linux and vice versa |
| Python version | Wheels are built per minor version; target is **3.12** |

The bundle records both, plus a SHA256 for every file.

## Building the bundle

On a machine with internet and the repository checked out:

```bash
# Linux target
python scripts/build_offline_bundle.py --platform linux

# Windows target
python scripts/build_offline_bundle.py --platform windows

# A subset, to keep it small
python scripts/build_offline_bundle.py --platform linux --tools garak promptfoo
```

Result:

```
offline-bundle/
├── wheels/       Python wheels for the target platform
├── sources/      archives of tools installed from git (garak, pyrit, agentdojo)
├── npm/          promptfoo tarball
├── MANIFEST.json platform, versions, SHA256 per file
├── SHA256SUMS    for `sha256sum -c`
└── README.txt    short instructions to ship with it
```

Expected size: **~515 MB for Linux**, ~720 MB if you also ship the Windows
PyRIT variant. Almost all of it is `torch`, about 514 MB uncompressed. With
every tool and the npm cache the figure reaches ~1.9 GB.

## Installing at the customer

```bash
export CYBRA_OFFLINE_DIR=/opt/cybra/offline-bundle
cybra setup --tools garak pyrit agentdojo bipia promptfoo
```

On Windows the variable is set differently — `export` is a POSIX shell builtin
and does not exist in `cmd.exe` or PowerShell:

```powershell
$env:CYBRA_OFFLINE_DIR = 'D:\cybra\offline-bundle'   # PowerShell
```

```cmd
set CYBRA_OFFLINE_DIR=D:\cybra\offline-bundle        :: cmd.exe
```

Either way it applies to the current session only. `setx` would persist it, but
it also leaks into every later process, which is rarely what you want for a
one-off install.

With `CYBRA_OFFLINE_DIR` set, no network is used:

| What | How it is installed offline |
|------|------------------------------|
| Python packages | `--no-index --find-links=<bundle>/wheels` |
| garak, PyRIT, AgentDojo | git lines in `locks/*.txt` are rewritten to the local archives in `<bundle>/sources` |
| BIPIA | 28 wheels from `locks/bipia.txt`, installed into the main environment |
| promptfoo | `npm ci --offline --cache=<bundle>/npm` |

Both spellings of the command work; the flag is the one used everywhere in
the UI and the docs:

```bash
cybra setup --tools garak pyrit    # explicit flag
cybra setup garak pyrit            # same, positional
cybra setup                        # garak, PyRIT, AgentDojo, promptfoo
```

Note the last line: a bare `cybra setup` installs four tools, **not** BIPIA.
BIPIA is the one tool that must be named explicitly:

```bash
cybra setup --tools bipia
```

Setup prints the mode before it starts, so you can see at a glance whether it
will reach the network:

```
Режим: офлайн
  bundle : /opt/cybra/offline-bundle
  колёс  : 184
  архивов: 3
  npm    : есть
  сеть не используется
```

Without `CYBRA_OFFLINE_DIR` it prints `Режим: онлайн (PyPI + npm)` — which is
the signal that a machine with no internet will hang on timeouts.

The second row is easy to miss and worth stating plainly. `garak` is pinned in
its lock file as a git URL:

```
garak @ git+https://github.com/NVIDIA/garak.git@93aa9cdec309...
```

`--no-index` does **not** cover this: it restricts package lookup on an index,
while a git URL is handled by a separate mechanism that clones the repository.
Without rewriting, installation on an air-gapped host fails at that line even
though `sources/garak-*.tar.gz` sits right next to it.

`cybra setup` therefore rewrites those lines into a temporary
`<tool>.offline.txt` and installs from the local archives. If an archive is
missing from the bundle, the line is left untouched and the install fails
loudly — a partially installed tool that silently skips its target would be
worse than a clear failure.

Before installing, verify integrity:

```bash
cd /opt/cybra/offline-bundle
sha256sum -c SHA256SUMS
```

## Re-running setup after a failed attempt

On Windows a half-finished `.tools/<tool>` directory cannot always be deleted:
antivirus, the search indexer or a just-finished pip process holds the `.pyd`
and `.dll` files, and deletion fails with "Access denied". `uv venv` then
refuses to work with the existing directory, so a retry is impossible.

`cybra setup` handles this: it retries deletion, and if the files are still
locked it renames the stale directory aside and creates a fresh environment.
The leftover `<tool>.stale-<timestamp>` folder can be deleted later, once the
antivirus has finished with it.

If a run fails for another reason, simply run the same command again. Setup is
per-tool, so a failure in one tool does not affect the others.

## Which benchmarks are affected

Eight benchmarks ship with the console. Only three need nothing from a bundle:

| Benchmark | How it is installed | Bundle needed |
|-----------|--------------------|---------------|
| HarmBench, JailbreakBench, Security Regression | pure Python, ships in the image | no |
| BIPIA | vendored code in `vendor/bipia` + 28 wheels from `locks/bipia.txt` | **yes** |
| garak | git + 174 wheels | **yes** |
| PyRIT | git + 108 wheels | **yes** |
| AgentDojo | git + 70 wheels | **yes** |
| promptfoo | npm package | **yes** |

BIPIA is the easy one to get wrong. `vendor/bipia` is the upstream data
builders, vendored unchanged and shipped in the image — but importing
`bipia.data` also pulls `pandas`, `jsonlines`, `nltk` and `transformers`,
which are *not* in the image. The console reports the gap honestly: those
four imports are probed before a run starts, and BIPIA shows as not
installed with `cybra setup --tools bipia` as the hint. Name it explicitly —
a bare `cybra setup` does not include it.

So a deployment that runs only HarmBench, JailbreakBench and Security
Regression needs no bundle at all.

## Requirements on the target machine

- **glibc 2.28 or newer** for Linux — Debian 10+, Ubuntu 20.04+, RHEL 8+.
  Check with `ldd --version`. Older systems are not supported: current numpy
  and torch publishes no wheels for them.
- **Python 3.12** for the host process. The bundle wheels are built for cp312.
- **Node.js 22+** if the deployment needs promptfoo.
- `uv` — `cybra setup` uses it to create per-tool environments. **You do
  not need to install it separately when using a bundle**: a version
  built for the target platform ships inside `wheels/`, and setup
  installs it automatically if it is missing. On a machine with network
  access, `pip install uv` is enough.

## Verifying that it really works offline

This step is not optional. A machine where the packages are already in the
pip cache will "work" without any bundle, and the check proves nothing.

1. Take a clean machine, VM or container.
2. Disable networking completely — `ip link set eth0 down`, or no interface
   at all. Not just a proxy setting.
3. Copy the bundle over, run `sha256sum -c`, then `cybra setup`.
4. Run a benchmark to the end.
5. Confirm nothing tried to reach out: `cybra setup` output and the tool logs
   should contain no connection errors.

## Known limitations

- Bundles are **per platform and per Python version**. One bundle does not
  cover both Linux and Windows; build two.
- The `sources/` archives are for tools installed from git. If a deployment
  needs newer versions, rebuild the bundle rather than patching it in place.
- Wheels are pinned by `locks/*.txt`. Changing a version means rebuilding.
- A self-hosted repository (devpi for Python, Verdaccio for npm) is a better
  fit than files if you deploy to many machines and update often. Files suit
  one-off installs.
