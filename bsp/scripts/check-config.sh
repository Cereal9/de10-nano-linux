#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Verify that every option in a Kconfig fragment survived into the final .config.
#
# Usage: check-config.sh <.config> <fragment>...
#
# merge_config.sh only warns when olddefconfig drops or changes a requested
# value (usually an unmet dependency). This turns that into a hard error.
set -euo pipefail

if [[ $# -lt 2 ]]; then
	echo "usage: $0 <.config> <fragment>..." >&2
	exit 2
fi

config=$1
shift
fail=0

while IFS= read -r line; do
	if [[ $line =~ ^(CONFIG_[A-Za-z0-9_]+)=(.*)$ ]]; then
		sym=${BASH_REMATCH[1]}
		val=${BASH_REMATCH[2]}
		if ! grep -qxF "$sym=$val" "$config"; then
			got=$(grep -E "^(# )?${sym}[= ]" "$config" || echo "absent")
			echo "config: wanted $sym=$val, got: $got" >&2
			fail=1
		fi
	elif [[ $line =~ ^#\ (CONFIG_[A-Za-z0-9_]+)\ is\ not\ set$ ]]; then
		sym=${BASH_REMATCH[1]}
		if grep -qE "^$sym=" "$config"; then
			echo "config: wanted $sym off, got: $(grep -E "^$sym=" "$config")" >&2
			fail=1
		fi
	fi
done < <(cat "$@")

if [[ $fail -ne 0 ]]; then
	echo "config: $config does not match the fragment(s) above" >&2
	exit 1
fi
echo ">> $(basename "$(dirname "$config")") config matches fragment"
