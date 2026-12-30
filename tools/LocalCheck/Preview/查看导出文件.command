#!/bin/zsh
set -eu
cd "$(dirname "$0")"
exec /usr/bin/python3 -I -B preview.py --results "$@"
