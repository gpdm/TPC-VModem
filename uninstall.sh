#!/usr/bin/env bash
#
# TPC-VModem - Uninstallation
# License: Creative Commons Attribution-NonCommercial-ShareAlike 4.0
# https://creativecommons.org/licenses/by-nc-sa/4.0/
#
set -euo pipefail

APP_DIR=/opt/vmodem
SYSTEMD_DIR=/etc/systemd/system
PROFILE_UUID=7939b865-1d6f-48a0-a7bc-4fc60b448e31
pigpio_modified=0

# Optional removal candidates, not a record of packages installed by setup.sh.
removable_packages=(
    ppp socat containernetworking-plugins squid lighttpd vsftpd
    pigpio python3-pigpio python3-lgpio
)

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
confirm() {
    local answer
    read -rp "$1 [y/N] " answer || return 1
    [[ "$answer" =~ ^[Yy]$ ]]
}
owned_link() {
    [[ -L "$1" ]] && [[ $(readlink -m -- "$1") == "$APP_DIR/"* ]]
}
remove_link() {
    if owned_link "$1"; then
        printf 'Removing %s\n' "$1"
        rm -- "$1"
    fi
}
stop_unit() {
    local units
    # An unloaded unit cannot be running. Missing optional units are normal.
    units=$(systemctl list-units --all --plain --no-legend "$1")
    if [[ -n "$units" ]]; then
        systemctl stop "$1"
    fi
}
package_installed() {
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) == installed ]]
}

remove_integration() {
    local unit link dir family table
    local pigpio_override=$SYSTEMD_DIR/pigpiod.service.d/zz-tpc-vmodem.conf
    local units active_profiles
    local links=() owned_links=()

    echo '[1/5] Removing udev integration and stopping services'
    remove_link /etc/udev/rules.d/99-vmodem.rules
    udevadm control --reload-rules
    udevadm settle

    units=$(systemctl list-units --all --plain --no-legend 'vmodem@*.service' 'vmodem-dns@*.service')
    while read -r unit _; do
        [[ -n "$unit" ]] || continue
        stop_unit "$unit"
    done <<< "$units"
    if owned_link "$SYSTEMD_DIR/squid.service.d/visp.conf"; then
        stop_unit squid.service
    fi
    if owned_link "$SYSTEMD_DIR/lighttpd.service.d/visp.conf"; then
        stop_unit lighttpd.service
    fi
    if owned_link "$SYSTEMD_DIR/vsftpd.service.d/visp.conf"; then
        stop_unit vsftpd.service
    fi
    for unit in vmodem-soundd.service vmodem-soundd_pigpio.service \
                vmodem-soundd_lgpio.service vmodem-network.service; do
        stop_unit "$unit"
    done

    echo '[2/5] Removing network and system integration'
    # Normally ExecStopPost removes the VISP interface and firewall tables.
    # Also clean up residual state from interrupted installations.
    # Keep the original profile in APP_DIR for a possible reinstallation.
    if command -v nmcli >/dev/null; then
        active_profiles=$(nmcli -t -f UUID connection show --active)
        if grep -Fxq "$PROFILE_UUID" <<< "$active_profiles"; then
            nmcli connection down uuid "$PROFILE_UUID"
        fi
    fi
    if command -v nft >/dev/null; then
        local tables
        tables=$(nft list tables)
        for family in ip ip6; do
            for table in subscriber visp; do
                [[ "$family:$table" != ip6:visp ]] || continue
                if grep -Fxq "table $family $table" <<< "$tables"; then
                    nft delete table "$family" "$table"
                fi
            done
        done
    fi

    # Identify all matching links before removing any of their targets.
    for dir in /etc/systemd /etc/ppp /etc/NetworkManager/system-connections; do
        [[ -d "$dir" ]] || continue
        mapfile -d '' -t links < <(find "$dir" -type l -print0)
        for link in "${links[@]}"; do
            if owned_link "$link"; then
                owned_links+=("$link")
            fi
        done
    done
    for link in "${owned_links[@]}"; do
        printf 'Removing %s\n' "$link"
        rm -- "$link"
    done
    # The alias can be dangling after removal of its backend.
    link=$SYSTEMD_DIR/vmodem-soundd.service
    if [[ -L "$link" ]]; then
        case $(readlink -- "$link") in
            vmodem-soundd_pigpio.service|vmodem-soundd_lgpio.service) rm -- "$link" ;;
        esac
    fi
    if [[ -f "$pigpio_override" ]]; then
        stop_unit pigpiod.service
        if systemctl is-enabled --quiet pigpiod.service; then
            systemctl disable pigpiod.service
        fi
        rm -- "$pigpio_override"
        pigpio_modified=1
    fi
    if [[ -f "$SYSTEMD_DIR/pigpiod.service" ]] &&
       grep -Fxq 'Description=pigpio daemon for TPC-VModem' "$SYSTEMD_DIR/pigpiod.service"; then
        systemctl disable --now pigpiod.service
        rm -- "$SYSTEMD_DIR/pigpiod.service"
        pigpio_modified=0
    fi
    for dir in "$SYSTEMD_DIR"/{squid,lighttpd,vsftpd,pigpiod}.service.d; do
        [[ ! -d "$dir" ]] || rmdir -- "$dir" 2>/dev/null || true
    done
    systemctl daemon-reload
    if command -v nmcli >/dev/null; then nmcli connection reload; fi
    stop_unit systemd-journald@vmodem.service
    if getent passwd vmodem-audio >/dev/null; then userdel vmodem-audio; fi
    if getent group vmodem-audio >/dev/null; then groupdel vmodem-audio; fi

    echo 'Squid, Lighttpd and vsftpd remain disabled if managed by VModem; their original configuration files are retained.'
}

configure_retained_pigpiod() {
    local state
    ((pigpio_modified)) || return 0
    state=$(systemctl show -p LoadState --value pigpiod.service 2>/dev/null) || return 0
    [[ "$state" == loaded ]] || return 0
    echo 'The pigpiod service is retained, with its original configuration.'
    if confirm 'Enable pigpiod at boot for independent use?'; then
        systemctl enable pigpiod.service
    fi
}

remove_packages() {
    local package choice
    local installed=() selected=()
    echo '[3/5] Optional APT package removal'
    for package in "${removable_packages[@]}"; do
        if package_installed "$package"; then
            installed+=("$package")
        fi
    done
    ((${#installed[@]})) || return 0
    printf '  %s\n' "${installed[@]}"
    echo 'These packages may also be used by other applications.'
    echo '(A) Remove all listed packages'
    echo '(I) Select packages individually'
    echo '(N) Keep all packages'
    read -rp 'Enter your selection [N]: ' choice || return 0
    case "$choice" in
        a|A) selected=("${installed[@]}") ;;
        i|I)
            for package in "${installed[@]}"; do
                if confirm "Remove $package?"; then selected+=("$package"); fi
            done ;;
        *) return 0 ;;
    esac
    if ((${#selected[@]})); then
        apt-get remove "${selected[@]}" || echo 'WARNING: Package removal did not complete.' >&2
    fi
}

((EUID == 0)) || fail 'Run as root: sudo bash uninstall.sh'
(($# == 0)) || fail 'Usage: sudo bash uninstall.sh'
cd /
echo 'TPC VModem Uninstallation'
confirm 'Remove TPC VModem system integration and disconnect active clients?' || exit 0
remove_integration
remove_packages
configure_retained_pigpiod

echo '[4/5] Optional project directory removal'
if [[ -d "$APP_DIR" ]] && confirm "Delete $APP_DIR including all saved configuration and FTP archive content?"; then
    rm -rf -- "$APP_DIR"
fi

echo '[5/5] Uninstallation complete'
echo 'General system packages, WiFi settings and historical logs are retained.'
