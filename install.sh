#!/bin/sh
# Copyright (C) 2026 Xyragen
# SPDX-License-Identifier: GPL-3.0-or-later

# Build Doggy and install the binaries, shaders, desktop entry, icon, and man
# pages. Supports --prefix=PATH and --uninstall.

set -eu

prefix="${PREFIX:-/usr/local}"
uninstall=0

usage() {
	cat <<'EOF'
Usage: ./install.sh [--prefix=PATH] [--uninstall]

  --prefix=PATH  install prefix (default /usr/local or $PREFIX)
  --uninstall    remove installed files
  --help, -h     show this help
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
	--prefix=*)
		prefix="${1#*=}"
		shift
		;;
	--prefix)
		if [ $# -lt 2 ]; then
			echo "install.sh: --prefix needs a path" >&2
			exit 1
		fi
		prefix="$2"
		shift 2
		;;
	--uninstall)
		uninstall=1
		shift
		;;
	--help | -h)
		usage
		exit 0
		;;
	*)
		echo "install.sh: unknown argument: $1" >&2
		usage >&2
		exit 1
		;;
	esac
done

case "$prefix" in
/*) ;;
*)
	echo "install.sh: prefix must be an absolute path: $prefix" >&2
	exit 1
	;;
esac

cd "$(dirname "$0")"

if [ "$uninstall" -eq 0 ]; then
	if ! command -v odin >/dev/null 2>&1; then
		echo "install.sh: odin is not in PATH" >&2
		exit 1
	fi
	if ! command -v make >/dev/null 2>&1; then
		echo "install.sh: make is not in PATH" >&2
		exit 1
	fi
	make build
fi

need_sudo=0
if [ "$(id -u)" -ne 0 ] && [ -z "${DESTDIR:-}" ]; then
	if [ -d "$prefix" ]; then
		if [ ! -w "$prefix" ]; then
			need_sudo=1
		fi
	else
		parent="$prefix"
		while [ ! -d "$parent" ]; do
			parent="$(dirname "$parent")"
		done
		if [ ! -w "$parent" ]; then
			need_sudo=1
		fi
	fi
fi

run_make() {
	if [ "$need_sudo" -eq 1 ]; then
		if ! command -v sudo >/dev/null 2>&1; then
			echo "install.sh: cannot write to $prefix and sudo is not available" >&2
			echo "install.sh: run as root or use --prefix=\$HOME/.local" >&2
			exit 1
		fi
		sudo make "$@" PREFIX="$prefix"
	else
		make "$@" PREFIX="$prefix"
	fi
}

if [ "$uninstall" -eq 1 ]; then
	run_make uninstall
	echo "Uninstalled doggy from $prefix"
else
	run_make install
	echo "Installed doggy to $prefix"
fi
