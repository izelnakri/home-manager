#!/usr/bin/env bash
# sos-sync: one folder (~/Sync) kept the same on all your devices by Syncthing. See sync.nix.
#
#   sos-sync                 status: this device's ID, the folder, who's connected, paused or not
#   sos-sync pair PEER       once per pair of your machines (over SSH): each adds the other + the folder
#   sos-sync qr              this device's ID as a QR code, for the phone's Syncthing app
#   sos-sync accept          add devices waiting to connect (your phone after scanning) + share the folder
#   sos-sync pause|resume    by hand; `network` does it by itself on metered connections
set -u
home=${SOS_SYNC_HOME:?}   # Syncthing's config dir (config.xml: the API key)
folder=${SOS_SYNC_FOLDER:?}
api=http://127.0.0.1:8384/rest

key() { sed -n 's:.*<apikey>\(.*\)</apikey>.*:\1:p' "$home/config.xml"; }
rest() { # METHOD PATH [JSON]
  curl -fsS -X "$1" -H "X-API-Key: $(key)" ${3:+-H 'Content-Type: application/json' -d "$3"} "$api$2"
}
wait_api() { for _ in $(seq 60); do rest GET /system/ping >/dev/null 2>&1 && return; sleep 1; done; echo "Syncthing isn't running (systemctl status syncthing)" >&2; return 1; }
my_id() { rest GET /system/status | jq -r .myID; }

ensure_folder() { # the shared folder, created once (Syncthing keeps it from then on)
  rest GET /config/folders/sync >/dev/null 2>&1 && return
  mkdir -p "$folder"
  rest PUT /config/folders/sync "$(jq -n --arg p "$folder" '{id: "sync", label: "Sync", path: $p, fsWatcherEnabled: true}')" >/dev/null
}

add() { # NAME ID: trust a device and share the folder with it
  local name=$1 id=$2
  rest PUT "/config/devices/$id" "$(jq -n --arg id "$id" --arg n "$name" \
    '{deviceID: $id, name: $n, autoAcceptFolders: true,
      addresses: ["dynamic", ("tcp://" + $n + ":22000")]}')" >/dev/null # by name: pi4-route's fastest link, else Tailscale
  local f; f=$(rest GET /config/folders/sync | jq --arg id "$id" '.devices |= (map(select(.deviceID != $id)) + [{deviceID: $id}])')
  rest PUT /config/folders/sync "$f" >/dev/null
  echo "syncing $folder with $name"
}

pair() { # PEER (one of your machines, reachable over SSH)
  local peer=$1 theirs
  theirs=$(ssh "$peer" sos-sync id) || return 1
  add "$peer" "$theirs"
  # shellcheck disable=SC2029 # our name and ID, expanded here on purpose
  ssh "$peer" sos-sync add "$(uname -n)" "$(my_id)" >/dev/null && echo "paired with $peer"
}

accept() { # devices that asked to connect (e.g. the phone after scanning `sos-sync qr`)
  local pending id name
  pending=$(rest GET /cluster/pending/devices)
  [ "$(jq length <<<"$pending")" -gt 0 ] || { echo "nobody waiting: on the phone, add this device (sos-sync qr) first"; return; }
  jq -r 'to_entries[] | "\(.key) \(.value.name // "device")"' <<<"$pending" | while read -r id name; do
    read -rp "add $name ($id)? [y/N] " ok </dev/tty; [ "$ok" = y ] && add "$name" "$id"
  done
}

network() { # pause on metered connections (phone tethering, mobile hotspots), resume otherwise
  local m; m=$(busctl get-property org.freedesktop.NetworkManager /org/freedesktop/NetworkManager \
    org.freedesktop.NetworkManager Metered 2>/dev/null | awk '{ print $2 }')
  case $m in 1 | 3) rest POST /system/pause >/dev/null && echo "metered network: sync paused" ;;
             *) rest POST /system/resume >/dev/null && echo "sync running" ;; esac
}

status() {
  local s c
  echo "this device: $(my_id)"
  s=$(rest GET "/db/status?folder=sync")
  echo "$folder: $(jq -r '"\(.state), \(.globalFiles) files, \(.needFiles) to fetch"' <<<"$s")"
  c=$(rest GET /system/connections)
  rest GET /config/devices | jq -r --argjson c "$c" --arg me "$(my_id)" '.[] | select(.deviceID != $me) |
    "  \(.name): \(if $c.connections[.deviceID].connected then "connected (\($c.connections[.deviceID].address))"
      elif $c.connections[.deviceID].paused then "paused" else "not connected" end)"'
}

case ${1:-status} in
  status) wait_api && status ;;
  init) wait_api && ensure_folder && network ;; # syncthing's ExecStartPost
  pair) wait_api && pair "${2:?usage: sos-sync pair PEER}" ;;
  qr) wait_api && my_id | qrencode -t ansiutf8 && my_id ;;
  accept) wait_api && accept ;;
  pause) rest POST /system/pause >/dev/null && echo paused ;;
  resume) rest POST /system/resume >/dev/null && echo resumed ;;
  network) network ;;
  # Called over SSH by the other machine:
  id) wait_api && my_id ;;
  add) wait_api && ensure_folder && add "${2:?NAME}" "${3:?ID}" ;;
  *) echo "usage: sos-sync [status | pair PEER | qr | accept | pause | resume]" >&2; exit 2 ;;
esac
