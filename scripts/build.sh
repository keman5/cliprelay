#!/bin/bash
set -euo pipefail
exec "$(dirname "$0")/../cliprelay/build.sh" "$@"
