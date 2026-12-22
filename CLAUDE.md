## Project Overview

ONLYOFFICE OneClickInstall-Workspace — one-click installer scripts for ONLYOFFICE Workspace (Docs, Mail, CRM, Projects, Calendar) supporting Docker (recommended) and native Linux package (DEB/RPM) deployment.

## Tech Stack

Bash/Shell, Docker, MySQL (8.x for new installs), Elasticsearch, Mono/.NET, Redis, RabbitMQ, Vagrant (testing), GitHub Actions

## Project Structure

```
workspace-install.sh              — Workspace Edition entry point
workspace-enterprise-install.sh   — Enterprise Edition entry point
groups-install.sh                 — Groups (Community Server) entry point
install.sh                        — Main Docker installer
install-Debian.sh                 — Debian package installer wrapper
install-RedHat.sh                 — RedHat package installer wrapper
install-Debian/                   — Debian-specific scripts
  bootstrap.sh                    — System bootstrap
  install-preq.sh                 — Prerequisites (APT)
  install-app.sh                  — App installation
  tools.sh                        — OS detection, hardware check call, hold_package_version
install-RedHat/                   — RedHat-specific scripts
  bootstrap.sh                    — System bootstrap
  install-preq.sh                 — Prerequisites (YUM)
  install-app.sh                  — App installation
  tools.sh                        — Hardware check call, interactive confirmation helper
common/                           — Scripts shared by the DEB and RPM installers
  check-ports.sh                  — Installed-component detection and port checks (ss)
  swap.sh                         — Swap file creation (fallocate, dd fallback)
  hardware.sh                     — Hardware requirements check
  validate.sh                     — Argument validation for the DEB and RPM wrappers
  logging.sh                      — Wrapper log: masked command line, host summary, compacted output kept after a failed run
tests/vagrant/                    — Vagrant multi-OS test infrastructure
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
# Vagrant-based multi-OS testing
cd tests/vagrant
TEST_CASE='--local-install' OS='base-ubuntu2204' vagrant up

# Docker installation test
sudo bash install.sh --skiphardwarecheck true

# Smoke test of an installed portal (env is described at the top of tests/smoke/smoke.py)
bash tests/vagrant/smoke-test.sh                                       # the VM brought up from tests/vagrant
WS_SERVICES=docker bash tests/smoke/run-smoke.sh                       # Docker installation on this host
```

The smoke test completes the first-run wizard (`WS_ADMIN_EMAIL`, `WS_ADMIN_PASSWORD`), so run it on a test
installation only. CI runs it after the health check in `ci.yml`, `ci-update.yml` and `ci-docker-install.yml`.
The Enterprise packages ask for a license in the wizard: `ci.yml` passes the `LICENSE_ENTERPRISE` secret as `WS_LICENSE`;
without a license the checks that need a login are skipped.

Supported OS: RHEL 9, CentOS 9 Stream/10, Debian 12/13, Ubuntu 22.04/24.04/26.04 (authoritative list in README, auto-updated by CI)

## Key Patterns

- Entry point scripts (`workspace-install.sh`, etc.) route to `install.sh` for Docker or `install-{Debian,RedHat}.sh` for packages
- `install.sh` manages full Docker lifecycle: network creation, volume management, container orchestration
- Custom overlay network `onlyoffice` for inter-service communication
- Hardware checks: 4 CPU cores, 8GB RAM, 40GB disk, 6GB swap minimum
- Three editions: Workspace, Workspace Enterprise, Groups
- JWT auto-generation if secret not provided
- Supports external MySQL, Elasticsearch, Document Server, Mail Server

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
