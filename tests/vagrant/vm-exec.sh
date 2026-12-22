#!/bin/bash
# Run a shell script as root in the Vagrant VM (WS_EXEC of the smoke test); base64 keeps its quoting intact over ssh
cd "$(dirname "$0")" || exit 1
exec vagrant ssh --no-tty -c "echo $(printf '%s' "$1" | base64 -w0) | base64 -d | sudo sh" -- -q
