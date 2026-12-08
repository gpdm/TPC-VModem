#!/usr/bin/env bash
#
# TPC-VModem - Installation and system configuration
#
# Installs project files, system dependencies and systemd services.
#
# Developed for TPC-VModem:
#   Gianpaolo Del Matto (THE PHINTAGE COLLECTOR), 2026
#
# Part of TPC-VModem, an extension of Oliver Molini's original
# VMODEM project (2020-2022).
#
# License: Creative Commons Attribution-NonCommercial-ShareAlike 4.0
# https://creativecommons.org/licenses/by-nc-sa/4.0/
#
set -euo pipefail

APP_DIR=/opt/vmodem
GIT_REPO=https://github.com/gpdm/TPC-VModem.git
GIT_BRANCH=v2
SYSTEMD_BASE_DIR=/etc/systemd
SYSTEMD_SYSTEM_DIR=${SYSTEMD_BASE_DIR}/system
OS_ID=
OS_VERSION=
OS_CODENAME=
PI_MODEL=
PI_GENERATION=0
PIGPIO_SUPPORTED=0
SOUND_BACKEND=

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

check_os() {
    # This implementation of check_os() is more strict than the detect_os() function
    # found in the lib/vmodem/platform.inc shared library.
    # Setup must be more torough in detecting the OS and Raspberry Pi platform
    # before the installation proceeds.
    [[ -r /etc/rpi-issue ]] || fail 'Cannot detect the operating system (/etc/rpi-issue is missing).'
    [[ -r /etc/os-release ]] || fail 'Cannot detect the operating system (/etc/os-release is missing).'
    . /etc/os-release
    OS_ID=${ID:-}
    OS_VERSION=${VERSION_ID:-}
    OS_CODENAME=${VERSION_CODENAME:-}
    [[ ":${OS_ID}:${ID_LIKE:-}:" == *debian* ]] || \
        fail "Unsupported operating system '${ID:-unknown}': a Debian-based system is required."
    [[ "${OS_VERSION}" == 12 || "${OS_VERSION}" == 13 ]] || \
        fail "Unsupported Debian version '${OS_VERSION:-unknown}': only Debian 12 (Bookworm) and 13 (Trixie) are supported."

    # Identify Raspberry Pi OS using its distribution-specific release marker.
    if ! grep -q '^Raspberry Pi reference' /etc/rpi-issue 2>/dev/null; then
        fail 'Unsupported operating system: Raspberry Pi OS is required.'
    fi
}

detect_raspberry_pi_platform() {
    # Shared lib/vmodem/platform.inc detection must remain synchronized with this implementation.
    # setup.sh can't rely on an external include during initial setup.
    PI_MODEL=Unknown
    if [[ -r /proc/device-tree/model ]]; then
        PI_MODEL=$(tr -d '\000' < /proc/device-tree/model)
    fi

    if [[ "$PI_MODEL" == *"Raspberry Pi 500"* ]]; then
        PI_GENERATION=5
    elif [[ "$PI_MODEL" == *"Raspberry Pi Compute Module 5"* || "$PI_MODEL" == *"Compute Module 5"* ]]; then
        PI_GENERATION=5
    elif [[ "$PI_MODEL" == *"Raspberry Pi 5"* ]]; then
        PI_GENERATION=5
    elif [[ "$PI_MODEL" == *"Raspberry Pi 400"* ]]; then
        PI_GENERATION=4
    elif [[ "$PI_MODEL" == *"Raspberry Pi 4"* ]]; then
        PI_GENERATION=4
    elif [[ "$PI_MODEL" == *"Raspberry Pi Compute Module 4"* || "$PI_MODEL" == *"Compute Module 4"* ]]; then
        PI_GENERATION=4
    elif [[ "$PI_MODEL" == *"Raspberry Pi 3"* || "$PI_MODEL" == *"Raspberry Pi Zero 2"* ]]; then
        PI_GENERATION=3
    elif [[ "$PI_MODEL" == *"Raspberry Pi Compute Module 3"* || "$PI_MODEL" == *"Compute Module 3"* ]]; then
        PI_GENERATION=3
    elif [[ "$PI_MODEL" == *"Raspberry Pi 2"* ]]; then
        PI_GENERATION=2
    elif [[ "$PI_MODEL" == *"Raspberry Pi Compute Module 1"* || "$PI_MODEL" == *"Compute Module 1"* ]]; then
        PI_GENERATION=1
    elif [[ "$PI_MODEL" == *"Raspberry Pi Zero"* ]]; then
        PI_GENERATION=1
    elif [[ "$PI_MODEL" == *"Raspberry Pi Model "* ]]; then
        PI_GENERATION=1
    else
        PI_GENERATION=0
    fi

    PIGPIO_SUPPORTED=0
    if [[ "$OS_VERSION" == 12 ]] &&
       [[ "$PI_GENERATION" == 1 || "$PI_GENERATION" == 2 ||
          "$PI_GENERATION" == 3 || "$PI_GENERATION" == 4 ]]; then
        PIGPIO_SUPPORTED=1
    fi
}

fetch_project() {
    echo '[1/7] Fetching project files'

    if [[ -d "${APP_DIR}/.git" ]]; then
        echo "Updating existing installation in ${APP_DIR}"

        # Synchronize the local installation with the upstream branch.
        # Local modifications to tracked files are discarded.
        git -C "${APP_DIR}" fetch origin "$GIT_BRANCH" ||
            fail 'Could not fetch updates.'
        git -C "${APP_DIR}" checkout -f -B "$GIT_BRANCH" FETCH_HEAD ||
            fail 'Could not synchronize the working tree.'

        echo "Installation directory: ${APP_DIR}"
        return
    fi

    # Fresh installation, or migration of a legacy flat installation.
    local clone_tmp
    clone_tmp="$(mktemp -d /opt/.vmodem-clone.XXXXXX)" || fail 'Could not create a temporary directory.'
    if ! git clone --branch "$GIT_BRANCH" "$GIT_REPO" "$clone_tmp/vmodem"; then
        rm -rf "$clone_tmp"
        fail "Could not clone $GIT_REPO"
    fi

    if [[ -d "${APP_DIR}" ]]; then
        echo 'Migrating legacy flat installation'
        # Keep existing per-port configurations.
        if [[ -d "${APP_DIR}/config" ]]; then
            cp -a -- "${APP_DIR}/config/." "$clone_tmp/vmodem/etc/portconfig/"
        fi
        rm -rf "${APP_DIR}"
    fi
    mv -- "$clone_tmp/vmodem" "${APP_DIR}"
    rm -rf "$clone_tmp"
    echo "Installation directory: ${APP_DIR}"
}

check_dependencies() {
    echo '[2/7] Checking system dependencies'
    local needed=() entry program package

    # Required to run the setup itself, not packages to install.
    command -v apt-get   >/dev/null 2>&1 || fail 'apt-get is required.'
    command -v systemctl >/dev/null 2>&1 || fail 'systemd is required.'
    command -v nmcli     >/dev/null 2>&1 || fail 'NetworkManager with nmcli is required.'

    # Check everything once, then install all missing packages together.
    # format is: program:package
    for entry in python3:python3 pppd:ppp \
                 nft:nftables xxd:xxd stty:coreutils sysctl:procps socat:socat \
                 /usr/lib/cni/host-local:containernetworking-plugins \
                 /usr/sbin/dnsmasq:dnsmasq-base \
                 /usr/sbin/squid:squid /usr/sbin/lighttpd:lighttpd \
                 /usr/sbin/vsftpd:vsftpd \
                 tc:iproute2 jq:jq wpa_cli:wpasupplicant; do
        program=${entry%%:*}
        package=${entry#*:}
        command -v "$program" >/dev/null 2>&1 || needed+=("$package")
    done

    if ! python3 -c 'import lgpio' >/dev/null 2>&1; then
        needed+=(python3-lgpio)
    fi

    if ((PIGPIO_SUPPORTED)); then
        command -v pigpiod >/dev/null 2>&1 || needed+=(pigpio)
        if ! python3 -c 'import pigpio' >/dev/null 2>&1; then
            needed+=(python3-pigpio)
        fi
    fi

    if ((${#needed[@]})); then
        printf 'Installing dependencies: %s\n' "${needed[*]}"
        apt-get update --error-on=any
        DEBIAN_FRONTEND=noninteractive apt-get install -y "${needed[@]}" || \
            fail 'Package installation failed.'
    else
        echo 'System dependencies: OK'
    fi

    # Functional checks after installation.
    python3 -c 'import lgpio' || fail 'Python cannot import lgpio.'
    if ((PIGPIO_SUPPORTED)); then
        python3 -c 'import pigpio' || fail 'Python cannot import pigpio.'
    fi
}

check_project() {
    echo '[3/7] Checking project files'
    local script
    local legacy_3proxy_repo=/etc/apt/sources.list.d/3proxy.sources
    local legacy_3proxy_dropin=${SYSTEMD_SYSTEM_DIR}/3proxy.service.d/visp.conf

    echo updating permissions ...
    for script in "${APP_DIR}"/bin/* "${APP_DIR}"/libexec/*; do
        [[ -f "$script" ]] && chmod 755 -- "$script"
    done

    # disable historic startup entries via /etc/rc.local, if present
    if [[ -f /etc/rc.local ]] && grep -Eq '^[[:space:]]*[^#]*vmodem' /etc/rc.local; then
        sed -i.pre-vmodem-setup -E '/^[[:space:]]*[^#]*vmodem/s/^/#/' /etc/rc.local
        echo 'NOTE: Legacy vmodem start entry found in /etc/rc.local'
        echo '      Command was commented out.'
        echo '      (backup saved as /etc/rc.local.pre-vmodem-setup)'
    fi

    # check if legacy vmodem service exists
    echo 'Migrating legacy vmodem.service, if present'
    if systemctl is-active --quiet vmodem.service > /dev/null 2>&1; then
        systemctl stop vmodem.service || fail 'Could not stop legacy vmodem.service.'
    fi
    if systemctl is-enabled --quiet vmodem.service > /dev/null 2>&1; then
        systemctl disable vmodem.service || fail 'Could not disable legacy vmodem.service.'
    fi
    [ -f "${SYSTEMD_SYSTEM_DIR}/vmodem.service" ] && rm -f "${SYSTEMD_SYSTEM_DIR}/vmodem.service"

    # Stop and disable the old proxy before Squid claims its explicit listener.
    if systemctl is-active --quiet 3proxy.service  2>/dev/null; then
        systemctl stop 3proxy.service || fail 'Could not stop the existing 3proxy service.'
    fi
    if systemctl is-enabled --quiet 3proxy.service 2>/dev/null; then
        systemctl disable 3proxy.service || fail 'Could not disable the existing 3proxy service.'
    fi

    # Remove only the repository and drop-in symlinks created by this project.
    if [[ -L "$legacy_3proxy_repo" ]]; then
        rm -f -- "$legacy_3proxy_repo"
    fi
    if [[ -L "$legacy_3proxy_dropin" ]]; then
        rm -f -- "$legacy_3proxy_dropin"
    fi

    # The old 3proxy repository embedded its signing key in the .sources file, so
    # removing the project-owned source link also removes that key integration.
    if [[ -d "${SYSTEMD_SYSTEM_DIR}/3proxy.service.d" ]]; then
        rmdir "${SYSTEMD_SYSTEM_DIR}/3proxy.service.d" 2>/dev/null || true
    fi
    if dpkg-query -s 3proxy >/dev/null 2>&1; then
        echo 'Purging the existing 3proxy package'
        DEBIAN_FRONTEND=noninteractive apt-get purge -y 3proxy || \
            fail 'Could not purge the existing 3proxy package.'
    fi

    echo 'Project scripts updated'
}

configure_pigpiod() {
    ((PIGPIO_SUPPORTED)) || return 0
    echo '[4/7] Configuring pigpiod'
    local pigpiod_bin config attempt
    local pigpiod_override_file=${SYSTEMD_SYSTEM_DIR}/pigpiod.service.d/zz-tpc-vmodem.conf

    pigpiod_bin="$(command -v pigpiod)" || fail 'pigpiod is unavailable.'
    config=$(printf '[Service]\nExecStart=\nExecStart=%s -l -m\n' "$pigpiod_bin")

    if systemctl cat pigpiod.service >/dev/null 2>&1; then
        # Keep the packaged unit; maintain only our drop-in.
        mkdir -p "$(dirname "$pigpiod_override_file")"
        printf '%s\n' "$config" > "$pigpiod_override_file"
        echo 'pigpiod: installed systemd override (-l -m)'
    else
        # Source installations may have no packaged systemd unit.
        cat > "${SYSTEMD_SYSTEM_DIR}/pigpiod.service" <<UNIT
[Unit]
Description=pigpio daemon for TPC-VModem

[Service]
Type=forking
ExecStart=$pigpiod_bin -l -m
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
        echo 'pigpiod: created systemd service (-l -m)'
    fi

    echo 'pigpiod: enabling and restarting service'
    systemctl daemon-reload
    systemctl enable pigpiod.service
    systemctl restart pigpiod.service || fail 'Could not restart pigpiod. Stop any manually started pigpiod first.'

    echo 'pigpiod: waiting for the daemon to accept connections (up to 10 seconds)'
    for attempt in {1..10}; do
        if python3 -c 'import pigpio, sys; pi = pigpio.pi(); ok = pi.connected; pi.stop(); sys.exit(0 if ok else 1)' >/dev/null 2>&1; then
            echo 'pigpiod: OK'
            return
        fi
        sleep 1
    done
    echo 'WARN: pigpiod did not become reachable. Check: journalctl -u pigpiod -n 30'
}

resolve_sound_backend() {
    local alias_target
    # Also recognize aliases created by the affected systemd versions.
    alias_target=$(readlink -- "${SYSTEMD_SYSTEM_DIR}/vmodem-soundd.service" 2>/dev/null || true)
    case "${alias_target##*/}" in
        vmodem-soundd_pigpio.service) echo pigpio ;;
        vmodem-soundd_lgpio.service) echo lgpio ;;
        *) echo '' ;;
    esac
}

configure_audio_account() {
    # Use a dedicated, non-login account for both audio backends.
    if ! getent group vmodem-audio >/dev/null; then
        groupadd --system vmodem-audio || fail 'Could not create the audio group.'
    fi
    if ! getent passwd vmodem-audio >/dev/null; then
        useradd --system --gid vmodem-audio --no-create-home \
            --home-dir /nonexistent --shell /usr/sbin/nologin vmodem-audio ||
            fail 'Could not create the audio user.'
    fi
    [[ $(id -u vmodem-audio) != 0 && $(id -g vmodem-audio) != 0 &&
       $(id -gn vmodem-audio) == vmodem-audio ]] ||
        fail 'Existing vmodem-audio account has unexpected privileges or group.'

    # lgpio uses the GPIO device permissions supplied by Raspberry Pi OS.
    # Only its systemd unit receives membership in the gpio group.
    getent group gpio >/dev/null || fail 'GPIO group missing; check Raspberry Pi OS GPIO device configuration.'

    # The service must be able to read its code and audio caches, but not
    # modify the installation. Its writable directory is managed by systemd.
    chown root:root "${APP_DIR}/libexec" "${APP_DIR}/share" \
        "${APP_DIR}/libexec/vmodem-soundd_lgpio.py" \
        "${APP_DIR}/libexec/vmodem-soundd_pigpio.py" \
        "${APP_DIR}/share/v34_sound_v2.bin.gz"
    chmod 755 "${APP_DIR}/libexec" "${APP_DIR}/share" \
        "${APP_DIR}/libexec/vmodem-soundd_lgpio.py" \
        "${APP_DIR}/libexec/vmodem-soundd_pigpio.py"
    chmod 644 "${APP_DIR}/share/v34_sound_v2.bin.gz"
    echo 'Audio service account: vmodem-audio'
}

configure_vmodem() {
    echo '[5/7] Installing dynamic VModem systemd services'
    local udev_rules_dir=/etc/udev/rules.d
    local nm_dir=${APP_DIR}/etc/NetworkManager/system-connections
    local nm_profile=$nm_dir/visp-infrastructure.nmconnection
    local cache_file=${APP_DIR}/libexec/ppp_noise_cache_v2.json.gz
    local unit

    # Preserve a supported sound backend, otherwise select the platform default.
    SOUND_BACKEND=$(resolve_sound_backend)
    if ((PIGPIO_SUPPORTED)); then
        case "$SOUND_BACKEND" in
            pigpio|lgpio) ;;
            *) SOUND_BACKEND=pigpio ;;
        esac
    else
        SOUND_BACKEND=lgpio
    fi

    # Stop existing sound daemons, including legacy independent unit identities.
    for unit in vmodem-soundd.service vmodem-soundd_pigpio.service vmodem-soundd_lgpio.service; do
        if systemctl is-active --quiet "$unit"; then
            systemctl stop "$unit" || fail "Could not stop $unit."
        fi
    done

    configure_audio_account

    # Install supported sound daemon units.
    ln -sfn "${APP_DIR}/etc/systemd/vmodem-soundd_lgpio.service" \
        "${SYSTEMD_SYSTEM_DIR}/vmodem-soundd_lgpio.service"

    if ((PIGPIO_SUPPORTED)); then
        ln -sfn "${APP_DIR}/etc/systemd/vmodem-soundd_pigpio.service" \
            "${SYSTEMD_SYSTEM_DIR}/vmodem-soundd_pigpio.service"
    else
        rm -f "${SYSTEMD_SYSTEM_DIR}/vmodem-soundd_pigpio.service"
    fi

    # Alias managed explicitly outside of systemctl, due to systemd issues
    # in handling symlinks outside the /etc/systemd path correctly.
    # References bugs:
    # https://github.com/systemd/systemd/issues/33565
    # https://github.com/systemd/systemd/issues/33513
    # https://github.com/gpdm/TPC-VModem/issues/1
    [[ -f "${SYSTEMD_SYSTEM_DIR}/vmodem-soundd_${SOUND_BACKEND}.service" ]] ||
        fail "Sound daemon unit vmodem-soundd_${SOUND_BACKEND}.service is missing."

    ln -sfn "vmodem-soundd_${SOUND_BACKEND}.service" \
        "${SYSTEMD_SYSTEM_DIR}/vmodem-soundd.service"

    echo "Sound daemon backend: ${SOUND_BACKEND}"

    # Prepare PPP noise cache for Raspberry Pi 1 and first generation Zero.
    if [[ ( "$PI_MODEL" == *"Raspberry Pi Model "* ||
            ( "$PI_MODEL" == *"Raspberry Pi Zero"* &&
              "$PI_MODEL" != *"Raspberry Pi Zero 2"* ) ) &&
          ! -f "$cache_file" ]]; then
        echo 'Preparing Raspberry Pi 1 or Zero PPP noise cache'
        python3 "${APP_DIR}/libexec/vmodem-soundd_${SOUND_BACKEND}.py" --prepare-noise-cache
    fi

    # The optional noise cache is prepared by root and read by either backend.
    if [[ -f "$cache_file" ]]; then
        chown root:root "$cache_file"
        chmod 644 "$cache_file"
    fi

    # Configure NetworkManager infrastructure.
    chown root:root "${APP_DIR}" "${APP_DIR}/etc" "${APP_DIR}/etc/NetworkManager" "$nm_dir" "$nm_profile"
    chmod go-w "${APP_DIR}" "${APP_DIR}/etc" "${APP_DIR}/etc/NetworkManager" "$nm_dir"
    chmod 600 "$nm_profile"
    ln -sfn "$nm_profile" /etc/NetworkManager/system-connections/visp-infrastructure.nmconnection
    nmcli connection reload || fail 'Could not reload NetworkManager profiles.'

    # Configure common logspace for VModem.
    ln -sfn "${APP_DIR}/etc/systemd/journald@vmodem.conf" "${SYSTEMD_BASE_DIR}/journald@vmodem.conf"
    if systemctl is-active --quiet systemd-journald@vmodem.service; then
        systemctl restart systemd-journald@vmodem.service
    fi

    # Install systemd units and udev rules for dynamic VModem.
    ln -sfn "${APP_DIR}/etc/systemd/vmodem@.service" "${SYSTEMD_SYSTEM_DIR}/vmodem@.service"
    ln -sfn "${APP_DIR}/etc/systemd/vmodem-network.service" "${SYSTEMD_SYSTEM_DIR}/vmodem-network.service"
    ln -sfn "${APP_DIR}/etc/systemd/vmodem-dns@.service" "${SYSTEMD_SYSTEM_DIR}/vmodem-dns@.service"
    ln -sfn "${APP_DIR}/etc/udev/99-vmodem.rules" "${udev_rules_dir}/99-vmodem.rules"

    # Register independent PPP hooks before triggering any existing adapters.
    ln -sfn "${APP_DIR}/libexec/vmodem-proxy.sh" /etc/ppp/ip-up.d/zz-vmodem-proxy
    ln -sfn "${APP_DIR}/libexec/vmodem-proxy.sh" /etc/ppp/ip-down.d/00-vmodem-proxy
    ln -sfn "${APP_DIR}/libexec/vmodem-shaper.sh" /etc/ppp/ip-up.d/zz-vmodem-shaper
    ln -sfn "${APP_DIR}/libexec/vmodem-shaper.sh" /etc/ppp/ip-down.d/00-vmodem-shaper
    echo 'PPP proxy and traffic shaper hooks installed'

    # Reload systemd and udev after all files have been installed.
    systemctl daemon-reload || fail 'Could not reload systemd.'
    udevadm control --reload-rules || fail 'Could not reload udev rules.'

    echo 'Dynamic VModem service template and udev rules installed'
}

configure_visp() {
    echo '[6/7] Configuring vISP services'

    if systemctl is-active --quiet lighttpd.service; then
        systemctl stop lighttpd.service || fail 'Could not stop the existing lighttpd service.'
    fi
    if systemctl is-active --quiet squid.service; then
        systemctl stop squid.service || fail 'Could not stop the existing Squid service.'
    fi
    if systemctl is-active --quiet vsftpd.service; then
        systemctl stop vsftpd.service || fail 'Could not stop the existing vsftpd service.'
    fi

    chown root:root "${APP_DIR}/etc/lighttpd/lighttpd.conf"
    chmod 644 "${APP_DIR}/etc/lighttpd/lighttpd.conf"
    chmod a+rx "${APP_DIR}" "${APP_DIR}/etc" "${APP_DIR}/etc/lighttpd" "${APP_DIR}/var/www"
    chown -R root:root "${APP_DIR}/var/www"
    chmod -R a+rX,go-w "${APP_DIR}/var/www"

    mkdir -p "${SYSTEMD_SYSTEM_DIR}/lighttpd.service.d"
    ln -sfn "${APP_DIR}/etc/systemd/lighttpd.service.d/visp.conf" \
        "${SYSTEMD_SYSTEM_DIR}/lighttpd.service.d/visp.conf"

    # squid configuration and service integration
    chown root:root "${APP_DIR}/etc/squid/squid.conf" \
        "${APP_DIR}/etc/systemd/squid.service.d/visp.conf"
    chmod 644 "${APP_DIR}/etc/squid/squid.conf" \
        "${APP_DIR}/etc/systemd/squid.service.d/visp.conf"
    chmod a+rx "${APP_DIR}" "${APP_DIR}/etc" "${APP_DIR}/etc/squid"
    mkdir -p /etc/squid "${SYSTEMD_SYSTEM_DIR}/squid.service.d"
    ln -sfn "${APP_DIR}/etc/squid/squid.conf" /etc/squid/squid.conf
    ln -sfn "${APP_DIR}/etc/systemd/squid.service.d/visp.conf" \
        "${SYSTEMD_SYSTEM_DIR}/squid.service.d/visp.conf"

    # vsftpd configuration and service integration
    chown root:root "${APP_DIR}/etc/vsftp/vsftpd.conf" \
        "${APP_DIR}/etc/systemd/vsftpd.service.d/visp.conf"
    chmod 644 "${APP_DIR}/etc/vsftp/vsftpd.conf" \
        "${APP_DIR}/etc/systemd/vsftpd.service.d/visp.conf"

    mkdir -p "${APP_DIR}/var/ftp/pub"
    chown root:root "${APP_DIR}/var" "${APP_DIR}/var/ftp" "${APP_DIR}/var/ftp/pub"
    chmod 755 "${APP_DIR}/var" "${APP_DIR}/var/ftp" "${APP_DIR}/var/ftp/pub"

    mkdir -p "${SYSTEMD_SYSTEM_DIR}/vsftpd.service.d"
    ln -sfn "${APP_DIR}/etc/systemd/vsftpd.service.d/visp.conf" \
        "${SYSTEMD_SYSTEM_DIR}/vsftpd.service.d/visp.conf"        

    if systemctl is-enabled --quiet lighttpd.service 2>/dev/null; then
        systemctl disable lighttpd.service ||
            fail 'Could not disable independent lighttpd startup.'
    fi
    if systemctl is-enabled --quiet squid.service 2>/dev/null; then
        systemctl disable squid.service ||
            fail 'Could not disable independent Squid startup.'
    fi
    if systemctl is-enabled --quiet vsftpd.service 2>/dev/null; then
        systemctl disable vsftpd.service ||
            fail 'Could not disable independent vsftpd startup.'
    fi
    systemctl daemon-reload
    if systemctl is-active --quiet vmodem-network.service; then
        # Apply the updated VISP addresses and firewall before starting services.
        # Existing adapters can be unplugged and reconnected after the upgrade.
        systemctl restart vmodem-network.service || fail 'Could not restart the vISP network.'
    fi
    echo 'vISP services configured'
}

activate_virtual_modems() {
    echo '[7/7] Activating connected USB serial adapters as virtual modems'
    # Trigger only after all packages, configurations, symlinks and units
    # are installed, so started modem instances find a complete system.
    udevadm trigger --action=add --subsystem-match=tty --sysname-match='ttyUSB*' ||
        fail 'Could not trigger existing ttyUSB devices.'
    udevadm trigger --action=add --subsystem-match=tty --sysname-match='ttyACM*' ||
        fail 'Could not trigger existing ttyACM devices.'
    echo 'Connected USB serial adapters activated'
}

bootstrap() {
    local self=$1 snapshot

    # Preserve the running installer before replacing project files.
    if [[ "$self" == "${APP_DIR}/"* ]]; then
        snapshot=$(mktemp /tmp/vmodem-setup.XXXXXX) || fail 'Could not create bootstrap snapshot.'
        trap "rm -f -- '$snapshot'" EXIT
        cp -- "$self" "$snapshot"
        exec /bin/bash "$snapshot" --bootstrap
    fi

    update_and_install
}

update_and_install() {
    # Only Git is needed before handing over to the updated installer.
    if ! command -v git >/dev/null 2>&1; then
        apt-get update --error-on=any
        DEBIAN_FRONTEND=noninteractive apt-get install -y git || \
            fail 'Could not install Git.'
    fi

    fetch_project
    echo 'Continuing with the updated installer'
    exec /bin/bash "${APP_DIR}/setup.sh" --install
}

install_project() {
    check_dependencies
    check_project
    if ((PIGPIO_SUPPORTED)); then
        configure_pigpiod
    fi
    configure_vmodem
    configure_visp
    activate_virtual_modems

    echo 'Setup complete.'
}

(($# <= 1)) || fail 'Usage: sudo bash setup.sh'
((EUID == 0)) || fail 'Run as root: sudo bash setup.sh'
check_os
detect_raspberry_pi_platform

# Resolve the script path before changing the working directory.
self=$(readlink -f -- "${BASH_SOURCE[0]}") || fail 'Could not resolve installer path.'

# The working directory may be removed during a legacy migration.
cd /

case "${1:-}" in
    '')
        bootstrap "$self"
        ;;
    --bootstrap)
        [[ "$self" == /tmp/vmodem-setup.* ]] || fail 'Invalid bootstrap context.'
        # Bash is already reading the snapshot through an open descriptor.
        rm -f -- "$self"
        update_and_install
        ;;
    --install)
        [[ "$self" == "${APP_DIR}/setup.sh" ]] || fail 'Invalid installation context.'
        install_project
        ;;
    *)
        fail 'Usage: sudo bash setup.sh'
        ;;
esac
