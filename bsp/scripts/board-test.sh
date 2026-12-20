#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Check a running DE10-Nano over SSH and print PASS / WARN / FAIL per item.
#
# Usage: board-test.sh [user@]host
#
# Read-only: it runs a few commands as the login user (no sudo) and changes
# nothing on the board. One SSH connection is shared by all checks, so a
# password is asked for at most once. Exit status: 0 if nothing failed.
#
# The checks are the ones done by hand when bringing the image up: kernel and
# memory, first boot (resize, host keys), services, clock, network, apt, the
# installed packages against bsp/rootfs/packages.lock, and the FPGA.
set -euo pipefail

[[ $# -eq 1 ]] || { echo "usage: $0 [user@]host" >&2; exit 2; }
target=$1
[[ $target == *@* ]] || target=de10@$target
top=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source-path=SCRIPTDIR/../.. source=versions.conf
source "$top/versions.conf"

work=$(mktemp -d)
sock="$work/ssh.sock"
cleanup() {
	ssh -o ControlPath="$sock" -O exit "$target" 2>/dev/null || true
	rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

ssh -o ControlMaster=yes -o ControlPath="$sock" -o ControlPersist=60 -o ConnectTimeout=10 \
	-fN "$target" || { echo "board-test: cannot connect to $target" >&2; exit 1; }
remote() { ssh -o ControlPath="$sock" "$target" "$@"; }

# Collect everything in one go: "key<TAB>value" lines.
remote 'bash -s' >"$work/facts" <<'EOF'
f() { printf '%s\t%s\n' "$1" "$2"; }
f kernel "$(uname -r)"
f arch "$(uname -m)"
f cpus "$(nproc)"
f mem_kb "$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)"
f state "$(systemctl is-system-running 2>/dev/null)"
f failed "$(systemctl list-units --state=failed --no-legend --plain 2>/dev/null | awk '{ printf "%s ", $1 }')"
f boot_time "$(systemd-analyze time 2>/dev/null | head -1 | sed 's/^Startup finished in //')"
f root_kb "$(df -k --output=size / | tail -1 | tr -d ' ')"
f root_dev "$(findmnt -n -o SOURCE /)"
f disk_kb "$(lsblk -bndo SIZE "/dev/$(lsblk -ndo PKNAME "$(findmnt -n -o SOURCE /)")" 2>/dev/null | awk '{ print int($1 / 1024) }')"
f root_rw "$(findmnt -n -o OPTIONS / | tr , '\n' | grep -x -m1 -e rw -e ro)"
f growroot_done "$([[ -e /var/lib/de10-growroot.done ]] && echo yes || echo no)"
f hostkey "$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null | awk '{ print $2 }')"
f machine_id "$([[ -s /etc/machine-id ]] && echo set || echo empty)"
f year "$(date +%Y)"
f ntp "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)"
f default_route "$(ip -4 route show default | awk '{ print $3; exit }')"
f ip "$(ip -4 -o addr show scope global | awk '{ print $2 " " $4; exit }')"
f dns "$(getent hosts deb.debian.org | awk '{ print $1; exit }')"
f apt_uris "$(grep -h '^URIs:' /etc/apt/sources.list.d/*.sources 2>/dev/null | awk '{ printf "%s ", $2 }')"
f fpga_state "$(cat /sys/class/fpga_manager/fpga0/state 2>/dev/null)"
for b in /sys/class/fpga_bridge/*; do
	[[ -e $b/name ]] && f "bridge_$(cat "$b/name")" "$(cat "$b/state")"
done
f leds "$(ls /sys/class/leds 2>/dev/null | grep -c '^de10:' || true)"
# hw/adc: the IIO device the ltc2308 driver registers, and one reading
# (in_voltage0_raw is world-readable; a read takes one interrupt).
adc= fft=
for d in /sys/bus/iio/devices/iio:device*; do
	[ "$(cat "$d/name" 2>/dev/null)" = ltc2308 ] && adc=$d
	[ "$(cat "$d/name" 2>/dev/null)" = ltc2308-fft ] && fft=$d
done
f adc_dev "$adc"
f fft_dev "$fft"
f adc_raw "$( [ -n "$adc" ] && cat "$adc/in_voltage0_raw" 2>&1)"
f adc_overlay "$( [ -d /sys/kernel/config/device-tree/overlays/adc ] && echo applied)"
# The scope (milestone D): the HDMI transmitter as the adv7513-scope driver
# sees it, the de10-scope service, and its web page on port 8080.
for h in /sys/bus/i2c/devices/*-0039; do
	[ -e "$h/vic" ] && f hdmi "$(cat "$h/connected") $(cat "$h/vic")"
done
f scope_service "$(systemctl is-active de10-scope.service 2>/dev/null)"
f scope_http "$( (exec 3<>/dev/tcp/127.0.0.1/8080 &&
	printf 'GET / HTTP/1.0\r\n\r\n' >&3 && timeout 2 head -1 <&3 | tr -d '\r') 2>/dev/null)"
EOF
remote "dpkg-query -W -f '\${Package} \${Version} \${Architecture}\n' | LC_ALL=C sort" >"$work/packages"

get() { awk -F'\t' -v k="$1" '$1 == k { print $2; exit }' "$work/facts"; }

pass=0 warn=0 fail=0
result() { # result PASS|WARN|FAIL|INFO <what> <detail>
	printf '%-4s  %-22s %s\n' "$1" "$2" "$3"
	case $1 in PASS) ((++pass)) ;; WARN) ((++warn)) ;; FAIL) ((++fail)) ;; esac
}
check() { # check <condition-result 0/1> <what> <detail> [WARN]
	if [[ $1 == 0 ]]; then result PASS "$2" "$3"; else result "${4:-FAIL}" "$2" "$3"; fi
}
t() { "$@" && echo 0 || echo 1; }

echo "DE10-Nano board test: $target ($(get ip))"
echo

want=${LINUX_TAG#v}
check "$(t [ "$(get kernel)" = "$want" ])" "kernel" "$(get kernel) (pinned $want)"
ok=1
[[ $(get arch) == armv7l && $(get cpus) == 2 ]] && ok=0
check "$ok" "CPU" "$(get arch), $(get cpus) cores"
mem_mb=$(($(get mem_kb) / 1024))
check "$(t [ "$mem_mb" -gt 900 ])" "memory (DDR3)" "${mem_mb} MiB visible to Linux"

state=$(get state)
case $state in
running) result PASS "systemd" "running, no failed units" ;;
*) result FAIL "systemd" "$state; failed: $(get failed)" ;;
esac
result INFO "boot time" "$(get boot_time)"

root_mb=$(($(get root_kb) / 1024))
disk_mb=$(($(get disk_kb) / 1024))
# Resized: within 10% of the card (the boot partitions and ext4 overhead
# take the rest), and growroot left its marker.
ok=1
[[ $(get growroot_done) == yes && $root_mb -gt $((disk_mb * 9 / 10)) ]] && ok=0
check "$ok" "rootfs resized" "${root_mb} MiB on a ${disk_mb} MiB card ($(get root_dev))"
check "$(t [ "$(get root_rw)" = rw ])" "rootfs writable" "$(get root_rw)"
check "$(t [ -n "$(get hostkey)" ])" "SSH host key" "$(get hostkey)"
check "$(t [ "$(get machine_id)" = set ])" "machine-id" "$(get machine_id)"

year=$(get year)
check "$(t [ "$year" -ge 2026 ])" "clock" "year $year"
check "$(t [ "$(get ntp)" = yes ])" "time sync (NTP)" "synchronized: $(get ntp)" WARN

check "$(t [ -n "$(get default_route)" ])" "network" "$(get ip), gateway $(get default_route)"
check "$(t [ -n "$(get dns)" ])" "DNS" "deb.debian.org -> $(get dns)"
uris=$(get apt_uris)
check "$(t grep -q 'deb.debian.org' <<<"$uris")" "apt sources" "$uris"

lock=$top/bsp/rootfs/packages.lock
if diff -q <(grep -v '^#' "$lock" | LC_ALL=C sort) "$work/packages" >/dev/null; then
	result PASS "packages" "$(wc -l <"$work/packages") match packages.lock"
else
	changed=$(diff <(grep -v '^#' "$lock" | LC_ALL=C sort) "$work/packages" | grep -c '^>' || true)
	result WARN "packages" "$changed differ from packages.lock (expected after apt upgrade or install)"
fi

fpga=$(get fpga_state)
if [[ $fpga == operating ]]; then
	result PASS "FPGA" "configured (fpga0: operating)"
	for br in lwhps2fpga hps2fpga fpga2hps; do
		s=$(get "bridge_$br")
		check "$(t [ "$s" = enabled ])" "bridge $br" "${s:-missing}"
	done
	leds=$(get leds)
	if [[ $leds -gt 0 ]]; then
		result PASS "hw/base LEDs" "$leds LEDs in /sys/class/leds (overlay loaded)"
	else
		result INFO "hw/base LEDs" "no de10:* LEDs (overlay not loaded, see docs/fpga.md)"
	fi
	if [[ $(get adc_overlay) == applied ]]; then
		raw=$(get adc_raw)
		if [[ -z $(get adc_dev) ]]; then
			result FAIL "hw/adc ADC" "overlay applied but no ltc2308 IIO device (driver loaded? dmesg | grep ltc2308)"
		elif [[ $raw =~ ^[0-9]+$ ]] && ((raw <= 4095)); then
			result PASS "hw/adc ADC" "in_voltage0_raw = $raw ($raw mV)"
		elif [[ $raw == *busy* && $(get scope_service) == active ]]; then
			# The IIO core refuses single reads while the buffer streams.
			result PASS "hw/adc ADC" "streaming to de10-scope (single reads busy meanwhile)"
		else
			result FAIL "hw/adc ADC" "in_voltage0_raw: ${raw:-no value}"
		fi
		fft=$(get fft_dev)
		check "$(t [ -n "$fft" ])" "hw/adc FFT" "${fft:-no ltc2308-fft IIO device}"
		read -r connected vic <<<"$(get hdmi)"
		if [[ -z $connected ]]; then
			result FAIL "HDMI" "no adv7513-scope device at I2C address 0x39"
		elif [[ $connected == 1 ]]; then
			check "$(t [ "$vic" = 4 ])" "HDMI" "monitor connected, VIC $vic (4 = 1280x720 at 60 Hz)"
		else
			result INFO "HDMI" "no monitor connected"
		fi
		s=$(get scope_service)
		check "$(t [ "$s" = active ])" "scope service" "de10-scope: ${s:-missing}"
		h=$(get scope_http)
		check "$(t grep -q ' 200' <<<"$h")" "web scope" "port 8080: ${h:-no answer}"
	fi
else
	result INFO "FPGA" "not configured (fpga0: ${fpga:-missing}); no .rbf on /boot"
fi

echo
echo "$pass passed, $warn warnings, $fail failed"
[[ $fail -eq 0 ]]
