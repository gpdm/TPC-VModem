#!/usr/bin/env bash
# Shared OS and Raspberry Pi detection.
#
# NOTE: setup.sh uses the same logic, but for apparent reasons duplicates
# it inline as for initial bootstrap, it can't rely on an external include.

OS_ID=
OS_VERSION=
OS_CODENAME=
PI_MODEL=Unknown
PI_GENERATION=0
PIGPIO_SUPPORTED=0

detect_os() {
    # This implementation of detect_os() is less strict than check_os()
    # function in (projectroot)/setup.sh.
    # Setup must be more torough in detecting the OS and Raspberry Pi platform
    # before the installation proceeds, which is not a requirement for scripts
    # using the shared library implementation.
    OS_ID=
    OS_VERSION=
    OS_CODENAME=
    if [[ -r /etc/os-release ]]; then
        # os-release is a trusted system assignment file.
        . /etc/os-release
        OS_ID=${ID:-}
        OS_VERSION=${VERSION_ID:-}
        OS_CODENAME=${VERSION_CODENAME:-}
    fi
}

detect_raspberry_pi_platform() {
    PI_MODEL=Unknown
    PI_GENERATION=0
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
    fi

    PIGPIO_SUPPORTED=0
    if [[ "$OS_VERSION" == 12 ]] &&
       [[ "$PI_GENERATION" == 1 || "$PI_GENERATION" == 2 ||
          "$PI_GENERATION" == 3 || "$PI_GENERATION" == 4 ]]; then
        PIGPIO_SUPPORTED=1
    fi
}
