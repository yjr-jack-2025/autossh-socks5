#!/bin/bash
set -euo pipefail

readonly AUTOSSH_SOCKS5_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$AUTOSSH_SOCKS5_ROOT/bin/autossh-socks5-install" "$@"
