#!/usr/bin/env bash
# sos-route: each peer's name (`mosh izels-pi4`, http://omnibook:5173, lan-mouse, Moonlight) on its
# fastest direct link, kept in /etc/hosts. See sos-route.nix for the policy.
#
#   sos-route-daemon   (the service) every few seconds: probe each candidate, write /etc/hosts
#   sos-route          print the routes per peer: the chosen one first, round trips, what's down
set -u
conf=${SOS_ROUTE_CONF:?}            # JSON: { "<peer>": [ { route, tier, address|mdns|lease }, ... ] }
state=${SOS_ROUTE_STATE:-/run/sos-route}
hosts=${SOS_ROUTE_HOSTS:-/etc/hosts}
mark="# sos-route"

# A candidate's address now, or nothing. Static addresses only count when directly on a link
# (we're on the peer's own cable/hotspot/Bluetooth network, not routed elsewhere by chance).
address() { # kind value peer
  case $1 in
    address) ip -4 route get "$2" 2>/dev/null | head -1 | grep -qE " via |^local " || echo "$2" ;;
    mdns) timeout 2 avahi-resolve-host-name -4 "$2" 2>/dev/null | awk '{ print $2; exit }' ;;
    # dnsmasq lease files: "<expiry> <mac> <ip> <hostname> <client-id>"; the newest wins.
    lease) for f in $2; do [ -r "$f" ] && cat "$f"; done 2>/dev/null |
      awk -v h="$3" '$4 == h { t = $1; a = $3 } END { if (a != "") print a }' ;;
  esac
}
# Average round trip in ms (3 pings, 1 s at most), or nothing.
rtt() { ping -n -q -c 3 -i 0.2 -W 1 "$1" 2>/dev/null | awk -F/ '/^rtt/ { print $5 }'; }

probe() { # peer -> lines "tier route address rtt|-" (all candidates in parallel)
  jq -r --arg p "$1" '.[$p][] | [.tier, .route, (if .address then "address" elif .mdns then "mdns" else "lease" end), (.address // .mdns // .lease)] | @tsv' "$conf" |
    while IFS=$'\t' read -r tier route kind value; do
      ( a=$(address "$kind" "$value" "$1"); r=; [ -n "$a" ] && r=$(rtt "$a")
        echo "$tier $route ${a:--} ${r:--}" ) &
    done
  wait
}

# The best: lowest tier that answers; in it the lowest round trip. The current route stays
# unless another is clearly faster (30% and 1 ms), so it doesn't flap between two close ones.
choose() { # probe-lines current-address -> "route address rtt" or nothing
  sort -k1,1n -k4,4g <<<"$1" | awk -v cur="$2" '
    $4 == "-" { next }
    !tier { tier = $1; best = $0 }
    $1 == tier && $3 == cur { kept = $0 }
    END {
      if (!tier) exit
      split(best, b, " ")
      if (kept != "") { split(kept, k, " "); if (!(b[4] < k[4] * 0.7 && k[4] - b[4] > 1)) best = kept }
      split(best, b, " "); print b[2], b[3], b[4]
    }'
}

write_hosts() { # lines "address peer"
  local new
  # shellcheck disable=SC2001 # (sed: every line)
  new=$(grep -v " $mark\$" "$hosts"; [ -n "$1" ] && sed "s/\$/ $mark/" <<<"$1")
  [ "$new" = "$(cat "$hosts")" ] && return
  printf '%s\n' "$new" > "$hosts.sos-route" && mv "$hosts.sos-route" "$hosts"
}

daemon() {
  mkdir -p "$state"
  trap 'write_hosts ""; exit 0' TERM INT
  while :; do
    lines=
    for peer in $(jq -r 'keys[]' "$conf"); do
      cur=$(awk '{ print $2 }' "$state/$peer" 2>/dev/null)
      p=$(probe "$peer"); best=$(choose "$p" "$cur")
      printf '%s\n' "$p" > "$state/$peer.probe"
      if [ -n "$best" ]; then
        # "<route> <address>", rewritten only when it changes: sos-share follows it (a path unit).
        read -r r a ms <<<"$best"
        if [ "$r $a" != "$(cat "$state/$peer" 2>/dev/null)" ]; then
          echo "$peer: $r $a ($ms ms)" # the journal
          echo "$r $a" > "$state/$peer"
        fi
        lines+="$a $peer"$'\n'
      else
        [ -e "$state/$peer" ] && echo "$peer: no direct link, DNS (Tailscale)"
        rm -f "$state/$peer" # nothing direct: the name falls through to DNS (Tailscale)
      fi
    done
    write_hosts "${lines%$'\n'}"
    sleep "${SOS_ROUTE_INTERVAL:-3}"
  done
}

status() {
  for peer in $(jq -r 'keys[]' "$conf"); do
    if [ -s "$state/$peer" ]; then
      read -r route addr < "$state/$peer"
      echo "$peer → $route $addr ($(awk -v a="$addr" '$3 == a { print $4; exit }' "$state/$peer.probe") ms)"
    else
      echo "$peer → tailscale (no direct link: the name goes to DNS / MagicDNS)"
    fi
    [ -s "$state/$peer.probe" ] && sort -k1,1n "$state/$peer.probe" |
      awk '{ printf "    tier %s  %-10s %-16s %s\n", $1, $2, $3, ($4 == "-" ? "down" : $4 " ms") }'
  done
}

case ${1:-status} in
  daemon) daemon ;;
  status) status ;;
  # The peer's direct "<route> <address>" now, or nothing (then: Tailscale).
  get) cat "$state/${2:?usage: sos-route get PEER}" 2>/dev/null || true ;;
  *) echo "usage: sos-route [status | get PEER]" >&2; exit 2 ;;
esac
