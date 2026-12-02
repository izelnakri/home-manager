# pi4-netd: the Pi's own Wi-Fi network ("izels-pi4"), on whenever it costs you nothing.
# (modules/raspberry-pi/remote.nix; tested with virtual radios: tests/pi4-hotspot.nix)
#
#   Wi-Fi uplink on 5 GHz -> hotspot ALONGSIDE it (second interface, same channel: the chip
#                            allows one channel), sharing the internet. A channel the chip
#                            refuses (DFS radar channels 52-144, or the country's rules) is
#                            remembered for 30 min and left alone.
#   Wi-Fi uplink on 2.4 GHz -> no hotspot: it would share Bluetooth's band and chip (headphones
#                            and keyboards stutter). ALLOW_24=1 allows it anyway.
#   Ethernet, no Wi-Fi    -> the whole radio is free: the hotspot on it, sharing Ethernet.
#   no network for $FALLBACK s (60) -> the hotspot on the whole radio (never unreachable); with
#                            nobody on it for 10 min, NetworkManager retries known Wi-Fi for 2 min.
#
# State for pi4-access / the dashboard: $STATE_DIR/state ("mode channel detail").
# Env (tests): IFC (wifi device), AP_IF (uap0), INTERVAL, FALLBACK, ALLOW_24, STATE_DIR,
# SSID, ADDR (10.42.4.1/24), PSK_CMD (prints the hotspot password), HOTSPOT_CMD (pi4-hotspot).
set -u
interval=${INTERVAL:-10}
fallback=${FALLBACK:-60}
ap_if=${AP_IF:-uap0}
ssid=${SSID:-izels-pi4}
addr=${ADDR:-10.42.4.1/24}
ip_addr=${addr%/*}
prefix=${ip_addr%.*}
state_dir=${STATE_DIR:-/run/pi4-netd}
hotspot=${HOTSPOT_CMD:-pi4-hotspot}
mkdir -p "$state_dir"

wifi_if() { [ -n "${IFC:-}" ] && { echo "$IFC"; return; }; nmcli -t -f DEVICE,TYPE dev | awk -F: '$2 == "wifi" && $1 != "'"$ap_if"'" { print $1; exit }'; }
say() { echo "$*"; }
setstate() { echo "$*" > "$state_dir/state.tmp" && mv "$state_dir/state.tmp" "$state_dir/state"; }
fallback_on() { nmcli -t -f NAME connection show --active | grep -qx pi4-hotspot; }
eth_up() { nmcli -t -f TYPE,STATE dev | grep -q '^ethernet:connected$'; }
# The Wi-Fi uplink's frequency (MHz), empty when the Wi-Fi isn't a connected client.
uplink_freq() { iw dev "$1" link 2>/dev/null | awk '/freq:/ { print int($2); exit }'; }
chan_of() { f=$1; if [ "$f" -ge 5000 ]; then echo $(( (f - 5000) / 5 )); elif [ "$f" -eq 2484 ]; then echo 14; else echo $(( (f - 2407) / 5 )); fi; }
refused() { [ -e "$state_dir/refused-$1" ] && [ $(( $(date +%s) - $(cat "$state_dir/refused-$1") )) -lt 1800 ]; }

share_pid() { cat "$state_dir/hostapd.pid" 2>/dev/null; }
share_chan() { cat "$state_dir/share-chan" 2>/dev/null; }
share_running() { p=$(share_pid); [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }
# Anything left of it (hostapd can die on its own when the uplink switches channel: uap0 and
# dnsmasq stay behind).
share_present() { share_running || [ -e "$state_dir/dnsmasq.pid" ] || ip link show "$ap_if" >/dev/null 2>&1; }

share_down() {
  for f in hostapd dnsmasq; do
    p=$(cat "$state_dir/$f.pid" 2>/dev/null) && [ -n "$p" ] && kill "$p" 2>/dev/null
    rm -f "$state_dir/$f.pid"
  done
  iw dev "$ap_if" del 2>/dev/null
  rm -f "$state_dir/share-chan"
}

# Hotspot alongside the Wi-Fi uplink: $1 = wifi device, $2 = channel.
share_up() {
  wif=$1 ch=$2
  psk=$(${PSK_CMD:-"$hotspot" psk} 2>/dev/null)
  [ -n "$psk" ] || { say "no hotspot password yet"; return 1; }
  if ! ip link show "$ap_if" >/dev/null 2>&1; then
    iw dev "$wif" interface add "$ap_if" type __ap || return 1
    # Its own MAC (locally administered), or the chip/clients mix it up with the uplink.
    # Uplink already locally administered (02:..., USB sticks, virtual radios)? Flip its last bit instead.
    mac=$(cat "/sys/class/net/$wif/address")
    ap_mac="02:${mac#*:}"
    if [ "$ap_mac" = "$mac" ]; then ap_mac=$(printf '%s%02x' "${mac%:*}:" $(( 0x${mac##*:} ^ 1 ))); fi
    ip link set "$ap_if" address "$ap_mac" 2>/dev/null
  fi
  if [ "$ch" -le 14 ]; then mode=g; else mode=a; fi
  cat > "$state_dir/hostapd.conf" <<EOF
interface=$ap_if
driver=nl80211
ssid=$ssid
hw_mode=$mode
channel=$ch
ieee80211n=1
wmm_enabled=1
auth_algs=1
wpa=2
wpa_key_mgmt=WPA-PSK
rsn_pairwise=CCMP
wpa_passphrase=$psk
EOF
  ip addr replace "$addr" dev "$ap_if"
  hostapd -B -P "$state_dir/hostapd.pid" "$state_dir/hostapd.conf" >"$state_dir/hostapd.log" 2>&1 || {
    why=$(tail -3 "$state_dir/hostapd.log" | tr '\n' ' ')
    # Only the channel itself (DFS radar channel, country rules) is remembered for 30 min;
    # anything else is retried on the next round.
    if grep -qiE 'not allowed|dfs|no-ir|no IR|disabled channel|could not select hw_mode|channel .* not' "$state_dir/hostapd.log"; then
      say "channel $ch refused for a hotspot: $why"; date +%s > "$state_dir/refused-$ch"
    else say "hotspot failed to start on channel $ch (retrying): $why"; fi
    share_down; return 1; }
  ip link set "$ap_if" up
  dnsmasq --pid-file="$state_dir/dnsmasq.pid" --conf-file=/dev/null --interface="$ap_if" --bind-dynamic \
    --except-interface=lo --dhcp-range="$prefix.10,$prefix.200,255.255.255.0,12h" \
    --dhcp-option=option:router,"$ip_addr" --dhcp-option=option:dns-server,"$ip_addr" \
    --dhcp-leasefile="$state_dir/leases" --no-resolv --server=9.9.9.9 --server=1.1.1.1 || {
    say "DHCP for the hotspot failed"; share_down; return 1; }
  echo "$ch" > "$state_dir/share-chan"
  say "hotspot \"$ssid\" on channel $ch alongside the Wi-Fi (sharing its internet)"
}

offline=0 idle=0
while true; do
  wif=$(wifi_if)
  freq=""; [ -n "$wif" ] && ! fallback_on && freq=$(uplink_freq "$wif")
  if [ -n "$freq" ]; then
    # Wi-Fi uplink: hotspot alongside it when that costs nothing.
    offline=0; ch=$(chan_of "$freq")
    if [ "$freq" -lt 5000 ] && [ "${ALLOW_24:-0}" != 1 ]; then
      share_present && { say "Wi-Fi moved to 2.4 GHz: hotspot off (protects Bluetooth)"; share_down; }
      setstate "off 2.4GHz uplink on 2.4 GHz (Bluetooth's band): hotspot off"
    elif refused "$ch"; then
      share_present && share_down
      setstate "off $ch the chip refuses a hotspot on channel $ch (DFS/country rules)"
    elif share_running && [ "$(share_chan)" = "$ch" ]; then
      setstate "share $ch alongside the Wi-Fi, sharing its internet"
    else
      share_present && { say "Wi-Fi changed channel: moving the hotspot to $ch"; share_down; }
      if share_up "$wif" "$ch"; then setstate "share $ch alongside the Wi-Fi, sharing its internet"
      else setstate "off $ch hotspot refused on channel $ch"; fi
    fi
  else
    share_present && share_down
    if fallback_on; then
      # Our own hotspot holds the radio: Ethernet keeps it; otherwise retry Wi-Fi when idle.
      n=$(awk -v p="$prefix." 'NR > 1 && $3 == "0x2" && index($1, p) == 1' /proc/net/arp | wc -l)
      if eth_up; then setstate "radio - whole radio, sharing Ethernet"
      else
        if [ "$n" -gt 0 ]; then idle=0; else idle=$((idle + interval)); fi
        setstate "fallback - no network: own hotspot ($n devices)"
        if [ "$idle" -ge 600 ]; then
          say "hotspot idle for 10 min: trying the known Wi-Fi networks"
          "$hotspot" off; idle=0; offline=$(( -120 + interval ))
        fi
      fi
    elif [ -z "$wif" ]; then
      # No Wi-Fi radio at all (not yet probed, unplugged USB adapter): nothing to switch on.
      offline=0; setstate "off - no Wi-Fi device"
    elif eth_up; then
      say "Ethernet and no Wi-Fi uplink: hotspot on the whole radio"; "$hotspot" on >/dev/null 2>&1 || true; idle=0
    else
      offline=$((offline + interval))
      setstate "searching - no network for ${offline}s (hotspot at ${fallback}s)"
      if [ "$offline" -ge "$fallback" ]; then
        say "no network for ${fallback}s: opening the hotspot"; "$hotspot" on >/dev/null 2>&1 || true; offline=0 idle=0
      fi
    fi
  fi
  [ "${ROUNDS:-0}" != 0 ] && { ROUNDS=$((ROUNDS - 1)); [ "$ROUNDS" = 0 ] && exit 0; }
  sleep "$interval"
done
