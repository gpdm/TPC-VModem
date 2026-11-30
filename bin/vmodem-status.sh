#!/usr/bin/env bash
# TPC-VModem status script.
#
# yeah, I know, it's ugly, I just hacked it up in a minute.
# Not much boilerplate here for now.
# It's mainly for myself and does the job.

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
platform_inc=$SCRIPT_DIR/../lib/vmodem/platform.inc
[[ -r "$platform_inc" ]] || exit 1
source "$platform_inc"
detect_os_platform
detect_raspberry_pi_platform

echo "=== VModem Services ==="
systemctl list-units --all 'vmodem*'

echo "=== Infrastructure Services ==="
systemctl status vmodem-network.service --no-pager
systemctl status vmodem-soundd.service --no-pager
systemctl status vmodem-dns@dnsresolver.service --no-pager
systemctl status vmodem-dns@dnsproxy.service --no-pager
systemctl status squid.service --no-pager
systemctl status lighttpd.service --no-pager
if ((PIGPIO_SUPPORTED)); then
    systemctl status pigpiod.service --no-pager
fi

echo "=== Network Service Dependencies ==="
systemctl list-dependencies --reverse vmodem-network.service

echo "=== Service Enablement ==="
systemctl is-enabled squid.service lighttpd.service

echo "=== Virtual Network Interface ==="
ip addr show visp0

echo "=== Firewall Tables ==="
nft list tables

echo "=== Subscriber Firewall ==="
nft list table ip subscriber

echo "=== vISP Firewall ==="
nft list table ip visp

echo "=== Listening Sockets ==="
ss -lntup

echo "=== USB Serial Devices ==="
ls -l /dev/ttyUSB* /dev/ttyACM* 2>/dev/null

echo "=== Network Service Journal ==="
journalctl -u vmodem-network.service -n 50 --no-pager
