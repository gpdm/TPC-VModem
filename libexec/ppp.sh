#!/bin/bash
#
# TPC-VModem - PPP connection handler
#
# Original VMODEM implementation by Oliver Molini (2021)
# Original contributions:
#   Billy Stoughton II - Bug fixes and contributions
#
# TPC-VModem modifications and extensions:
#   Gianpaolo Del Matto (THE PHINTAGE COLLECTOR), 2026
#
# Original project:
# https://www.steptail.com/guides:virtual_modem
#
# License: Creative Commons Attribution-NonCommercial-ShareAlike 4.0
# https://creativecommons.org/licenses/by-nc-sa/4.0/
#
# Note on PPPD settings:
# - Make sure the noauth option is set (instead of auth)
# - Make sure DNS servers are defined (add ms-dns 1.2.3.4 twice)
#

# PPP record stream
# pppd writes its live serial record stream into this FIFO. The noise
# reader must keep draining the FIFO for the whole PPP session, even
# after it has stopped generating sound.
recordfifo="/run/tpc-vmodem-ppp-$$.fifo"
noise_session=0
pppd_pid=
monitor_pid=

# CNI host-local assigns one remote IP per PPP session.
ipam_config="/opt/vmodem/etc/ipam.json"
ipam_binary="/usr/lib/cni/host-local"
ipam_reserved=0


# Function: ipam_command
# Executes the CNI host-local IPAM plugin with the specified command (ADD or DEL).
# Sets up the necessary environment variables for the plugin to operate.
#
ipam_command () {
  CNI_COMMAND="$1" \
  CNI_CONTAINERID="vmodem-$$" \
  CNI_NETNS=/dev/null \
  CNI_IFNAME=vmodem0 \
  CNI_PATH=/usr/lib/cni \
    "$ipam_binary" < "$ipam_config"
}

# Function: exit_handler
# Cleans up the PPP record FIFO and releases the CNI IP reservation on exit.
#
exit_handler () {
  # Stop the PPP daemon if this script exits while the session is active.
  if [[ -n "$pppd_pid" ]] && kill -0 "$pppd_pid" 2>/dev/null; then
    kill "$pppd_pid" 2>/dev/null
    wait "$pppd_pid" 2>/dev/null
  fi

  # Stop the traffic statistics monitor.
  if [[ -n "$monitor_pid" ]]; then
    kill "$monitor_pid" 2>/dev/null
    wait "$monitor_pid" 2>/dev/null
  fi

  # Stop the daemon's reader before removing the FIFO.
  if [[ "$noise_session" == 1 ]]; then
    emit_fx_linenoise STOP "$recordfifo" >/dev/null || true
    noise_session=0
  fi
  rm -f "$recordfifo"

  # Release the CNI IP reservation if it was acquired.
  if [[ "$ipam_reserved" == 1 ]]; then
    if ! ipam_command DEL >/dev/null; then
      printf 'WARNING: Unable to release CNI IP reservation.\n' >&2
    fi
    ipam_reserved=0
  fi
}

# catch signals and ensure cleanup is performed
trap exit_handler EXIT
trap exit_handler HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Reserve an IP address before showing the fake login prompt.
if ! ipam_result="$(ipam_command ADD)"; then
  printf 'ERROR: Unable to allocate a remote IP address.\n' >&2
  exit 1
fi
ipam_reserved=1

# CNI returns CIDR notation, while pppd expects a plain IPv4 address.
if ! remote_ip="$(printf '%s\n' "$ipam_result" | jq -er '.ips[] | select(.address | contains(":") | not) | .address | split("/")[0]')" || [[ -z "$remote_ip" ]]; then
  printf 'ERROR: Invalid IPv4 allocation returned by CNI.\n' >&2
  exit 1
fi


# Trumpet Winsock 3.0 revision D for Windows 3.1
# by default requires a fake login shell.
#
# Windows 95 and 98 will not care for a login shell
# unless specifically told to expect one.
#
sendtty "\n\n`uname -sn`****\n\n"
sendtty  "Username: "; sleep 1; sendtty "\n"
sendtty  "Password: "; sleep 1; sendtty "\n"
sendtty  "Starting pppd...\n"
sendtty  "PPP>"
# End of fake login prompt.

# Optional PPP parameters, empty values add no pppd argument.
pppd_proxyarp=
pppd_debug=
[[ "${option_proxyarp:-0}" == 1 ]] && pppd_proxyarp=proxyarp
[[ "${option_debug:-0}" == 1 ]] && pppd_debug=debug

# Resolve this session's DNS settings without changing the configured values.
# Local DNS services are preferred when available. The transparent proxy
# additionally requires both the DNS proxy instance and 3proxy; otherwise
# the session falls back to regular resolution.
session_dns_primary=$dns_primary
session_dns_secondary=$dns_secondary
session_dnsproxy=0

dns_resolver_active=0
systemctl is-active --quiet vmodem-dns@dnsresolver.service && dns_resolver_active=1

if [[ "${option_dnsproxy:-0}" == 1 ]]; then
  if systemctl is-active --quiet vmodem-dns@dnsproxy.service && \
     systemctl is-active --quiet 3proxy.service; then
    session_dns_primary=100.64.255.153
    session_dns_secondary=100.64.255.153
    session_dnsproxy=1
  elif [[ "$dns_resolver_active" == 1 ]]; then
    printf 'WARNING: Transparent proxy requested but the DNS proxy or 3proxy is not active; falling back to the local DNS resolver.\n' >&2
    session_dns_primary=100.64.255.53
    session_dns_secondary=100.64.255.53
  else
    printf 'WARNING: Transparent proxy requested but no local DNS service is active; using configured DNS servers.\n' >&2
  fi
elif [[ "$dns_resolver_active" == 1 ]]; then
  session_dns_primary=100.64.255.53
  session_dns_secondary=100.64.255.53
else
  printf 'NOTE: Local DNS resolver is not active; using configured DNS servers.\n' >&2
fi
printf 'PPP DNS configuration: proxy=%s primary=%s secondary=%s\n' \
  "$session_dnsproxy" "$session_dns_primary" "$session_dns_secondary" >&2

# Use DCD carrier detection when modem control is enabled.
[[ "${option_modem_control:-1}" == 1 ]] && pppd_modem_control=modem || pppd_modem_control=local

# The PPP handler decides whether line noise is requested.
# ATM semantics remain outside the audio daemon.
noise_duration=
if [[ "$modem_profile" != ISDN* ]]; then
  case "${speaker_mode:-1}" in
    1) noise_duration="${linenoise_time:-4}" ;;
    2) noise_duration=CONTINUOUS ;;
  esac
fi

pppd_record_options=()
if [[ -n "$noise_duration" ]]; then
  if ! mkfifo "$recordfifo"; then
    printf 'ERROR: Unable to create PPP record FIFO.\n' >&2
    exit 1
  fi

  # Start the reader before pppd opens its record FIFO.
  if emit_fx_linenoise START "$recordfifo" "$noise_duration"; then
    noise_session=1
    pppd_record_options=(record "$recordfifo")
  else
    rm -f "$recordfifo"
    printf 'WARNING: PPP audio reader unavailable; recording disabled.\n' >&2
  fi
fi

# Run PPP daemon and establish a link.
pppd noauth nodetach "$pppd_modem_control" lock \
  $pppd_proxyarp $pppd_debug \
  lcp-echo-interval "$lcp_echo_interval" lcp-echo-failure "$lcp_echo_failure" \
  ms-dns "$session_dns_primary" ms-dns "$session_dns_secondary" \
  "100.64.254.1:$remote_ip" \
  ipparam "$profile_downstream:$profile_upstream:$session_dnsproxy" \
  "${pppd_record_options[@]}" \
  "/dev/$serport" "$baud" &
pppd_pid=$!

# Monitor the current session's PPP interface, if enabled.
if [[ "${option_tcstatus:-1}" == 1 ]]; then
  (
    # Wait until IPCP assigns the remote IP, then resolve the interface once.
    iface=
    while kill -0 "$pppd_pid" 2>/dev/null && [[ -z "$iface" ]]; do
      iface=$(ip -o -4 addr show | awk -v peer="$remote_ip" \
        '$0 ~ (" peer " peer "/") && $2 ~ /^ppp[0-9]+$/ {print $2; exit}')
      [[ -n "$iface" ]] || sleep 1
    done

    # Keep using the same interface throughout this PPP session.
    while [[ -n "$iface" ]] && kill -0 "$pppd_pid" 2>/dev/null; do
      printf 'Traffic Shaper Status (%s):\n' "$iface"
      tc -s qdisc show dev "$iface"
      tc -s qdisc show dev "ifb$iface"
      sleep "${tc_status_interval:-60}"
    done
  ) &
  monitor_pid=$!
fi

# Wait for the connection to end, then stop monitoring immediately.
wait "$pppd_pid"
pppd_status=$?
pppd_pid=

if [[ -n "$monitor_pid" ]]; then
  kill "$monitor_pid" 2>/dev/null
  wait "$monitor_pid" 2>/dev/null
  monitor_pid=
fi

printf "\nPPP link terminated with status %s.\n" "$pppd_status"
