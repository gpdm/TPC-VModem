#!/usr/bin/env bash

echo "=== VModem Services ==="
systemctl list-units --all 'vmodem*'

echo "=== Infrastructure Services ==="
systemctl status vmodem-network.service --no-pager
systemctl status vmodem-soundd.service --no-pager
systemctl status vmodem-soundd_pigpio.service --no-pager
systemctl status vmodem-soundd_lgpio.service --no-pager
systemctl status vmodem-dns@dnsresolver.service --no-pager
systemctl status vmodem-dns@dnsproxy.service --no-pager
systemctl status squid.service --no-pager
systemctl status lighttpd.service --no-pager
systemctl status pigpiod.service --no-pager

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
