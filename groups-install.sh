#!/bin/bash

# Installs ONLYOFFICE Groups from a copy of the repository. The published script of this name is workspace-install.sh with this edition, see .github/workflows/s3-release.yml
exec bash "$(dirname "$0")/workspace-install.sh" -it GROUPS "$@"
