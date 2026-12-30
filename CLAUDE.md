## Project Overview

ONLYOFFICE OneClickInstall-Workspace — one-click installer scripts for ONLYOFFICE Workspace (Docs, Mail, CRM, Projects, Calendar) supporting Docker (recommended) and native Linux package (DEB/RPM) deployment.

## Tech Stack

Bash/Shell, Docker, MySQL (8.x for new installs), Elasticsearch, Mono/.NET, Redis, RabbitMQ, Vagrant (testing), GitHub Actions

## Project Structure

```
workspace-install.sh              — Entry point, installs the edition of its INSTALLATION_TYPE line
workspace-enterprise-install.sh   — Calls workspace-install.sh for the Enterprise Edition; s3-release.yml publishes a complete script instead
groups-install.sh                 — The same for Groups (Community Server)
install.sh                        — Docker installer: loads its parts from install-Docker/ and starts them
install-Debian.sh                 — Debian package installer wrapper
install-RedHat.sh                 — RedHat package installer wrapper
install-Debian/                   — Debian-specific scripts
  bootstrap.sh                    — System bootstrap
  install-preq.sh                 — Prerequisites (APT)
  install-app.sh                  — App installation
  tools.sh                        — Architecture, OS and hardware checks, OS detection
install-RedHat/                   — RedHat-specific scripts
  bootstrap.sh                    — System bootstrap
  install-preq.sh                 — Prerequisites (YUM)
  install-app.sh                  — App installation
  tools.sh                        — Architecture, OS and hardware checks
install-Docker/                   — Parts of install.sh
  main.sh                         — Order of the installation, port check, directories
  args.sh                         — Defaults, command line parameters, help
  settings.sh                     — JWT, machine key and the settings of an installed portal
  components.sh                   — Newest version of an image, start of a container; used by all the components
  mysql.sh, elasticsearch.sh, document-server.sh, mail-server.sh, control-panel.sh, community-server.sh — One container each
common/                           — Scripts shared by the installers
  check-ports.sh                  — Installed-component detection and port checks (ss)
  swap.sh                         — Swap file creation (fallocate, dd fallback)
  community-server.sh             — Community Server steps: MySQL password and account migration, god gem, start timeout of Elasticsearch, number of nginx workers
  lib.sh                          — Errors, titles, questions, validation, installed packages, services, hardware and port checks
  deb.sh, rpm.sh                  — apt and debconf helpers; repositories, pinned keys, PostgreSQL and documentserver-configure on RPM
  deb-repos.sh                    — MySQL, Node.js and Redis repositories of the DEB installer, exclusion from unattended upgrades
  docs-db.sh                      — PostgreSQL database and user of Docs, values saved in local.json
  docker.sh                       — Docker installer: xtrace pauses, OS and ports checks, registry login, network
  containers.sh                   — Docker installer: Docker Engine, images, archives, containers and their settings
  logging.sh                      — Wrapper log: masked command line, host summary, compacted output kept after a failed run
tests/vagrant/                    — Vagrant multi-OS test infrastructure
tests/docker-args/                — Expected docker calls of install.sh and their check against a fake docker (tests/fake-bin)
tests/lint/                       — Check of the files shared with the other OneClickInstalls
tests/smoke/                      — Smoke test of an installed portal (smoke.py), shared by the Vagrant, Docker and Windows checks
```

## Usage

```bash
# Download and run (Workspace Edition)
curl -O https://download.onlyoffice.com/install/workspace-install.sh
sudo bash workspace-install.sh

# Key flags
--installationtype    WORKSPACE|WORKSPACE_ENTERPRISE|GROUPS
--update              true|false
--communityport       <PORT>     (default: 80)
--skiphardwarecheck   true|false
--jwtenabled          true|false
--jwtsecret           <SECRET>
--maildomain          <DOMAIN>
--installcs           true|false|pull   (Community Server)
--installdocs         true|false|pull   (Document Server)
--installmailserver   true|false|pull   (Mail Server)
--makeswap            true|false        (default: true)
--noninteractive      true|false        (Docker only; never ask questions, Mail Server needs --maildomain, default: false)
--localscripts        true|false        (use scripts from the current dir instead of downloading)
--logging             true|false        (default: true; keep a compacted OneClick*.log after a failed run, consumed by the entry scripts)
--gitbranch           <BRANCH>          (download scripts from this branch of OneClickInstall-Workspace)
```

## Docker Services

```
onlyoffice-community-server     — Main app (CRM, Projects, Calendar, Portal)
onlyoffice-document-server      — Document editors (Docs, Sheets, Slides)
onlyoffice-mail-server          — Mail server
onlyoffice-control-panel        — Admin control panel
onlyoffice-mysql-server          — MySQL database
onlyoffice-elasticsearch         — Search and indexing
```

## Testing

```bash
# Static checks of a pull request: syntax, ShellCheck (rules in .shellcheckrc), the docker calls of install.sh
git ls-files '*.sh' tests/fake-bin | xargs shellcheck --severity=warning
bash tests/docker-args/check.sh            # --update records the calls after a deliberate change

# Vagrant-based multi-OS testing
cd tests/vagrant
TEST_CASE='--local-install' OS='base-ubuntu2204' vagrant up

# Docker installation test
sudo bash install.sh --localscripts true --skiphardwarecheck true

# Smoke test of an installed portal (env is described at the top of tests/smoke/smoke.py)
bash tests/vagrant/smoke-test.sh                                       # the VM brought up from tests/vagrant
WS_SERVICES=docker bash tests/smoke/run-smoke.sh                       # Docker installation on this host
```

Pull request checks: `.gitea/workflows/lint.yml` runs in Gitea, where the pull requests are; the workflows of `.github/workflows` run only on the GitHub mirror (Gitea ignores that directory while `.gitea/workflows` exists). A ShellCheck warning or error fails it; a rule is switched off for all scripts in `.shellcheckrc`, for one place with a `# shellcheck disable=` line. `tests/docker-args/check.sh` runs `install.sh` against the fake CLI `tests/fake-bin/docker` (no Docker, no root) and compares every call that changes something with `tests/docker-args/expected/`; add a scenario to `tests/docker-args/scenarios.sh` for a new option. `tests/lint/shared-files.sh` lists the files that must stay identical in OneClickInstall-Docs and DocSpace-buildtools; its `Shared files` job is red when a file that the pull request changes is not the same in the other repositories on GitHub, in the branch of the same name or in `develop` (other differences are only warnings, unless the pull request changes the script itself): give the branches of one change the same name everywhere, push them all before you open the pull requests, and do not make it a required check.

The smoke test completes the first-run wizard (`WS_ADMIN_EMAIL`, `WS_ADMIN_PASSWORD`), so run it on a test
installation only. CI runs it after the health check in `ci.yml`, `ci-update.yml` and `ci-docker-install.yml`.
The Enterprise packages ask for a license in the wizard: `ci.yml` passes the `LICENSE_ENTERPRISE` secret as `WS_LICENSE`;
without a license the checks that need a login are skipped.
The `Update` job of `ci-docker-install.yml` (not on `master`) first installs with the scripts of `master`, the published ones, and passes the
wizard, then updates with the script of the branch: the wizard must not appear again (`WS_WIZARD_PASSED`), the owner
has to log in with the same password.

Supported OS: RHEL 9, CentOS 9 Stream/10, Debian 12/13, Ubuntu 22.04/24.04/26.04 (authoritative list in README, auto-updated by CI)

## Key Patterns

- Entry point scripts (`workspace-install.sh`, etc.) route to `install.sh` for Docker or `install-{Debian,RedHat}.sh` for packages
- The DEB and RPM entry scripts load every part with `load_part` (local with `--localscripts true`, otherwise downloaded); set a variable for other parts with a plain assignment (`export` for child processes), `declare` would keep it inside the function
- `common/lib.sh`, `deb.sh`, `rpm.sh`, `docs-db.sh`, `docker.sh` and `logging.sh` are the same in OneClickInstall-Docs and DocSpace-buildtools, `containers.sh` in OneClickInstall-Docs, `deb-repos.sh` and `swap.sh` in DocSpace-buildtools (apart from the license header): change all the copies
- `install.sh` only loads `install-Docker/main.sh` and calls `main "$@"`: marketplace images keep an `install.sh` of an earlier release, so keep `load_part`, `LOCAL_SCRIPTS` and `XTRACE_STATE` working
- The Docker installer manages the full lifecycle: network creation, volume management, container orchestration; the order of the components matters, a container gets the addresses of those started before it
- Custom overlay network `onlyoffice` for inter-service communication
- Hardware checks: 4 CPU cores, 8GB RAM, 40GB disk, 6GB swap minimum
- Docs images since 10.1 have zstd layers, which Docker before 23.0 cannot unpack: `pull_image` calls `update_docker` before the pull of a numeric Docker Hub version, for any other image when the pull fails with `invalid tar header`. It updates Docker with `--updatedocker true` or a yes in the terminal (`stop_for_docker_update` of each installer stops its containers with data first), otherwise the installer stops and the old container goes on running
- Three editions: Workspace, Workspace Enterprise, Groups
- JWT auto-generation if secret not provided
- Random MySQL passwords for a new database only: `set_mysql_passwords` in `install-Docker/mysql.sh`, `set_new_mysql_password` in `install-Debian/install-preq.sh`, `set_mysql_root_password` in `install-RedHat/install-app.sh`, for an installed MySQL `find_mysql_password` in `common/community-server.sh`; Control Panel has the default password of `mail_admin` built in, so that one stays unless MySQL is open to other hosts
- `--useasexternalserver true` opens Elasticsearch, which has no password, only together with `--installelasticsearch true`
- Supports external MySQL, Elasticsearch, Document Server, Mail Server: `read_settings` in `install-Docker/settings.sh` takes their addresses from the installed Community Server, on an update and when an installation adds a component to a stopped portal, so a new `--*ip`, `--*host` or `--*port` option needs a line there and both cases in `tests/docker-args/scenarios.sh`

## Review Focus

**Shell**: POSIX compatibility, quoting, `set -e`, error handling, root checks
**Security**: MySQL root password handling, JWT secret generation, machine key encryption
**Docker**: Container orchestration logic, volume persistence, network management
**Portability**: Multi-distro support (Debian/RedHat), version-specific workarounds
**Idempotency**: Install/update scripts must be safe to re-run
**Config**: Default credentials, exposed ports, service dependencies

## Git Workflow

- **Main branch**: `master`
- **Integration branch**: `develop`
- **Branch naming**: `feature/*`, `bugfix/*`, `hotfix/*`, `release/*`
