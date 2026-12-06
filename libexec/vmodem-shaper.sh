#!/bin/bash
# TPC-VModem traffic shaper, invoked by PPP ip-up.d and ip-down.d hooks.
# $1: PPP interface, $6: downstream:upstream[:dnsproxy[:linejitter[:modem_profile]]].

iface=$1
ifb="ifb${iface}"

# ensure we get consistent locale for string operations
LC_ALL=C

# Only manage PPP interfaces belonging to these hooks.
[[ "$iface" =~ ^ppp[0-9]+$ && ${#ifb} -le 15 ]] || exit 0

apply_shaping() {
  local dev=$1 rate=$2 queue_limit

  tc qdisc replace dev "$dev" root handle 1: tbf \
    rate "${rate}bit" burst 1600b latency 10s || return 1

  # No further shaping required if line jitter is disabled.
  [[ "$linejitter" == 1 ]] || return 0

  # Approximate the original 10 second TBF buffer in packets (1500 bytes).
  queue_limit=$(( (rate * 10 / 8 + 1600 + 1499) / 1500 ))

  # Simulate line characteristics based on the modem profile.
  case "$modem_profile" in
    ISDN)
      # ISDN typically has lower latency and less jitter compared to analog lines.
      tc qdisc replace dev "$dev" parent 1:1 handle 10: netem \
        limit "$queue_limit" delay 12ms 1ms 85% distribution normal \
        || return 1
      ;;

    *)
      # Default case simulates an analog telephone line with higher latency and jitter.
      # Currently, no individual profiles are implemented for the different analog modem standards.
      tc qdisc replace dev "$dev" parent 1:1 handle 10: netem \
        limit "$queue_limit" delay 50ms 4ms 85% distribution normal \
        loss gemodel 0.2% 35% 100% 0% || return 1
      ;;
  esac

  # According to the netem man page, packets are scheduled according to
  # their calculated departure time. This means that a packet sent later
  # may effectively overtake an earlier packet.
  # The FIFO queue is intended to preserve the original packet ordering.
  tc qdisc replace dev "$dev" parent 10:1 pfifo limit "$queue_limit"
}

case "$0" in
  */ip-up.d/*)
    [[ "$6" =~ ^[0-9]+:[0-9]+(:[01](:[01](:[A-Za-z0-9]+)?)?)?$ ]] || exit 0
    IFS=: read -r downstream upstream dnsproxy linejitter modem_profile <<< "$6"
    dnsproxy=${dnsproxy:-0}
    linejitter=${linejitter:-0}
    (( downstream > 0 && upstream > 0 )) || exit 1

    # Shape traffic sent by the Pi towards the retro computer.
    apply_shaping "$iface" "$downstream" || exit 1

    # Shape traffic received from the retro computer via a dedicated IFB.
    modprobe ifb || exit 1
    ip link add "$ifb" type ifb || exit 1
    ip link set "$ifb" up || exit 1
    apply_shaping "$ifb" "$upstream" || exit 1
    tc qdisc add dev "$iface" ingress || exit 1
    tc filter add dev "$iface" ingress protocol all matchall \
      action mirred egress redirect dev "$ifb" || exit 1
    ;;

  */ip-down.d/*)
    tc qdisc del dev "$iface" ingress 2>/dev/null || true
    tc qdisc del dev "$iface" root 2>/dev/null || true
    ip link del "$ifb" 2>/dev/null || true
    ;;
esac