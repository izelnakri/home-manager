#!/usr/bin/env bash
# sos-share: your keyboard + mouse and your audio, shared with your other machines over their
# fastest link (sos-route). See sos-share.nix.
#
#   sos-share                       status + a numbered menu
#   sos-share pair PEER             once per pair of machines (over SSH): each trusts the other's key
#   sos-share input on|off PEER     this machine's keyboard + mouse drive PEER's screen past the edge
#   sos-share audio to PEER | off   this machine's sound plays on PEER's speakers
#   sos-share refresh               (the path unit) lan-mouse onto each peer's current address
set -u
peers=${SOS_SHARE_PEERS:?}   # "omnibook:left izels-pi4:right" (where their screen is)
roc_ports=(10001 10002 10003) # ROC: audio, repair (FEC), control
lm() { lan-mouse cli "$@"; }

# Where to reach a peer: its direct link (sos-route), else Tailscale.
addr() { local r a; read -r r a <<<"$(sos-route get "$1")"; echo "${a:-$(tailscale ip -4 "$1" 2>/dev/null | head -1)}"; }
# Audio isn't encrypted (ROC): only the cable (physical) or Tailscale (WireGuard), never a shared Wi-Fi.
audio_addr() {
  local r a; read -r r a <<<"$(sos-route get "$1")"
  if [ "$r" = usb ]; then echo "$a"; else tailscale ip -4 "$1" 2>/dev/null | head -1; fi
}
# lan-mouse cli list: "id 0: omnibook:4242 (left) active: true, ips: {...}"
client_line() { lm list 2>/dev/null | awk -v h="$1:" 'index($3, h) == 1'; }
client_id() { client_line "$1" | awk '{ sub(":", "", $2); print $2; exit }'; }
fingerprint() { # this machine's lan-mouse key (made by the daemon on first start)
  openssl x509 -in "${XDG_CONFIG_HOME:-$HOME/.config}/lan-mouse/lan-mouse.pem" -outform DER 2>/dev/null |
    sha256sum | awk '{ gsub(/../, "&:", $1); sub(/:$/, "", $1); print $1 }'
}

refresh() { # point each lan-mouse client at its peer's current address
  local p name id a
  for p in $peers; do
    name=${p%%:*}; id=$(client_id "$name"); a=$(addr "$name")
    [ -n "$id" ] && [ -n "$a" ] && lm set-ips "$id" "$a" >/dev/null
  done
}

pair() { # PEER: exchange lan-mouse keys over SSH (authenticated by your SSH key / password)
  local peer=$1 mine theirs
  mine=$(fingerprint); [ -n "$mine" ] || { echo "no lan-mouse key yet: is lan-mouse running? (systemctl --user status lan-mouse)" >&2; return 1; }
  theirs=$(ssh "$peer" sos-share fingerprint) || return 1
  [ -n "$theirs" ] || { echo "$peer has no lan-mouse key yet" >&2; return 1; }
  lm authorize-key "$peer" "$theirs" && lm save-config
  # shellcheck disable=SC2029 # our name and key, expanded here on purpose
  ssh "$peer" sos-share authorize "$(uname -n)" "$mine" && echo "paired with $peer (keys: $theirs, ours $mine)"
}

input() { # on|off PEER
  local id; id=$(client_id "$2")
  [ -n "$id" ] || { echo "no lan-mouse client $2 (sos.share.peers)" >&2; return 1; }
  refresh
  if [ "$1" = on ]; then lm activate "$id"; else lm deactivate "$id"; fi
  lm save-config # remembered: the same after a reboot
  echo "input to $2: $1"
}

audio() { # to PEER | off
  local m
  for m in $(pactl list short modules | awk '$2 == "module-roc-sink" { print $1 }'); do pactl unload-module "$m"; done
  [ "$1" = to ] || { echo "audio: here"; return; }
  local peer=$2 a; a=$(audio_addr "$peer")
  [ -n "$a" ] || { echo "$peer: not on the cable or Tailscale (audio isn't encrypted, so not over shared Wi-Fi)" >&2; return 1; }
  ssh "$peer" sos-share audio-receive >/dev/null || return 1
  pactl load-module module-roc-sink remote_ip="$a" remote_source_port="${roc_ports[0]}" \
    remote_repair_port="${roc_ports[1]}" remote_control_port="${roc_ports[2]}" \
    sink_name="to-$peer" sink_properties=device.description="to-$peer" >/dev/null &&
    pactl set-default-sink "to-$peer" && echo "audio: on $peer ($a)"
}

audio_receive() { # idempotent: a ROC receiver played on this machine's speakers
  pactl list short modules | grep -q module-roc-source && return
  pactl load-module module-roc-source local_ip=0.0.0.0 local_source_port="${roc_ports[0]}" \
    local_repair_port="${roc_ports[1]}" local_control_port="${roc_ports[2]}" \
    sess_latency_msec=60 source_name=from-network >/dev/null &&
    pactl load-module module-loopback source=from-network latency_msec=20 >/dev/null
}

status() {
  local p name side id st
  for p in $peers; do
    name=${p%%:*}; side=${p#*:}
    id=$(client_id "$name")
    st=$(client_line "$name" | grep -q 'active: true' && echo on || echo off)
    printf '%-10s %-6s route %-24s input %-4s audio %s\n' "$name" "($side)" \
      "$(sos-route get "$name" | tr ' ' ':' | grep . || echo tailscale)" "${st:-?}" \
      "$(pactl get-default-sink 2>/dev/null | grep -q "^to-$name\$" && echo on || echo off)"
    [ -n "$id" ] || echo "           (lan-mouse not running: systemctl --user status lan-mouse)"
  done
}

menu() {
  status; echo
  local opts=() p name i choice
  for p in $peers; do
    name=${p%%:*}
    opts+=("input on $name" "input off $name" "audio to $name" "pair $name")
  done
  opts+=("audio off")
  for i in "${!opts[@]}"; do printf '%2d) %s\n' "$((i + 1))" "${opts[$i]}"; done
  read -rp "number (Enter: nothing): " choice
  [ -n "$choice" ] && [ "$choice" -ge 1 ] 2>/dev/null && [ "$choice" -le "${#opts[@]}" ] || return 0
  # shellcheck disable=SC2086 # the option is the words of a command
  main ${opts[$((choice - 1))]}
}

main() {
  case ${1:-menu} in
    menu) menu ;;
    status) status ;;
    refresh) refresh ;;
    pair) pair "${2:?usage: sos-share pair PEER}" ;;
    input) input "${2:?on|off}" "${3:?usage: sos-share input on|off PEER}" ;;
    audio) audio "${2:?to PEER | off}" "${3:-}" ;;
    # Called over SSH by the other machine:
    fingerprint) fingerprint ;;
    authorize) lm authorize-key "${2:?NAME}" "${3:?FINGERPRINT}" && lm save-config ;;
    audio-receive) audio_receive ;;
    *) echo "usage: sos-share [status | pair PEER | input on|off PEER | audio to PEER | audio off]" >&2; return 2 ;;
  esac
}
main "$@"
