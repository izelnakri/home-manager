# sos-netd: the Pi's own Wi-Fi network ("izels-pi4"), on whenever it costs you nothing.
# (modules/raspberry-pi/remote.nix; tested with virtual radios: tests/sos-hotspot.nix)
#
#   Wi-Fi uplink on 5 GHz -> hotspot ALONGSIDE it (second interface, same channel: the chip
#                            allows one channel), sharing the internet. A channel the chip
#                            refuses (DFS radar channels 52-144, or the country's rules) is
#                            remembered for 30 min and left alone.
#   Wi-Fi uplink on 2.4 GHz -> hotspot alongside it too (ALLOW_24=1, the default: idle, it only
#                            sends beacons; with traffic it shares Bluetooth's band, so headphones
#                            may stutter). ALLOW_24=0: no hotspot there.
#   Ethernet, no Wi-Fi    -> the whole radio is free: the hotspot on it, sharing Ethernet.
#   no Wi-Fi uplink       -> the phone's internet over Bluetooth if a paired phone shares it
#                            ("Bluetooth tethering" on: sos-tether, tried every round); left
#                            again once a Wi-Fi uplink is back (the phone's data and battery).
#   no Wi-Fi for $FALLBACK s (30; up to 3x while a connection is in progress, at boot say)
#                         -> the hotspot on the whole radio, also while on a phone's internet:
#                            any device gets in with its password, never unreachable. With nobody
#                            on it for 10 min, NetworkManager retries known Wi-Fi for 1 min.
#   (USB tethering is Ethernet to all of this.)
#
# State for sos-access / the dashboard: $STATE_DIR/state ("mode channel detail").
# Env (tests): IFC (wifi device), AP_IF (uap0), INTERVAL, FALLBACK, ALLOW_24, STATE_DIR,
# SSID, ADDR (10.42.4.1/24), PSK_CMD (prints the hotspot password), HOTSPOT_CMD (sos-hotspot),
# DNSMASQ_CONF, ADDR6 (router.nix: its DNS cache, the ad list, IPv6),
# TETHER_CMD (sos-tether).
set -u
interval=${INTERVAL:-10}
fallback=${FALLBACK:-30}
ap_if=${AP_IF:-uap0}
ssid=${SSID:-izels-pi4}
addr=${ADDR:-10.42.4.1/24}
ip_addr=${addr%/*}
prefix=${ip_addr%.*}
state_dir=${STATE_DIR:-/run/sos-netd}
hotspot=${HOTSPOT_CMD:-sos-hotspot}
tether=${TETHER_CMD:-sos-tether}
mkdir -p "$state_dir"

wifi_if() { [ -n "${IFC:-}" ] && { echo "$IFC"; return; }; nmcli -t -f DEVICE,TYPE dev | awk -F: '$2 == "wifi" && $1 != "'"$ap_if"'" { print $1; exit }'; }
say() { echo "$*"; }
setstate() { echo "$*" > "$state_dir/state.tmp" && mv "$state_dir/state.tmp" "$state_dir/state"; }
fallback_on() { nmcli -t -f NAME connection show --active | grep -qx sos-hotspot; }
# An Ethernet UPLINK: a wired device with the default route through it, not a phone's USB link.
# Round 13: "any connected ethernet device" counted the Fairphone on USB (cdc_ncm, 172.16.42.x, no
# gateway), so at boot the whole radio went to the hotspot and the Pi never joined its home Wi-Fi
# (tests/sos-netd.nix, "a phone's USB network"). A phone's USB tethering (rndis_host, ipheth) is
# a phone's internet: like Bluetooth tethering, known Wi-Fi still comes first. Was:
#   eth_up() { nmcli -t -f TYPE,STATE dev | grep -q '^ethernet:connected$'; }
# Round 13b: the backup routes over the USB cable (metric 900: the phone's internet via the Pi,
# the Pi's via the phone; usb-net.nix, usb-phone-net.nix) aren't an uplink either: the Fairphone
# gave its whole radio to the hotspot and never joined Wi-Fi.
eth_up() {
  local d drv
  # for d in $(ip -4 route show default | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") print $(i + 1) }'); do
  for d in $(ip -4 route show default | awk '{ m = 0; for (i = 1; i < NF; i++) { if ($i == "dev") d = $(i + 1); if ($i == "metric") m = $(i + 1) } if (m < 900) print d }'); do
    [ "$(nmcli -g GENERAL.TYPE dev show "$d" 2>/dev/null)" = ethernet ] || continue
    drv=$(basename "$(readlink -f "/sys/class/net/$d/device/driver" 2>/dev/null)" 2>/dev/null)
    case $drv in rndis_host|ipheth|cdc_ncm) continue ;; esac
    return 0
  done
  return 1
}
tether_up() { nmcli -t -f TYPE,STATE dev | grep -q '^bt:connected$'; } # a phone's internet (sos-tether)
# A phone on the Pi's own Bluetooth network (bt-access: its bnep link in the pan0 bridge). Asking
# a phone for its internet tears that link down (one Bluetooth link, two networks racing: seen
# on the unlock system, where the phone's SSH over Bluetooth dropped every ~16 s).
pan_client() { [ -n "$(ls /sys/class/net/pan0/brif 2>/dev/null)" ]; }
wifi_connecting() { nmcli -t -f DEVICE,STATE dev | grep -q "^$1:connecting"; }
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
  rm -f "$state_dir/share-chan" "$state_dir/share-mode"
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
  # The best the chip and the uplink allow, then plain 802.11n 20 MHz (as before) should the chip
  # refuse it: the uplink's own width (802.11ac 80 MHz on 5 GHz: the chip can't go wider, and on
  # its one channel the uplink's width is what fits). WPA2: the chip has no WPA3 (SAE) as an
  # access point (`iw list`: no SAE_OFFLOAD_AP), so offering it would fail phones that pick it.
  if [ "$ch" -le 14 ]; then mode=g; else mode=a; fi
  read -r w c < <(iw dev "$wif" info 2>/dev/null | awk '/channel/ { for (i = 1; i < NF; i++) { if ($i == "width:") w = int($(i + 1)); if ($i == "center1:") c = int($(i + 1)) } }
    END { print w + 0, c + 0 }')
  wide="ht_capab=[SHORT-GI-20]"
  if [ "$mode" = a ] && [ "$w" -ge 40 ]; then
    # The 40 MHz pair: 36/40, 44/48, ..., 149/153: the lower one adds the upper (HT40+).
    if [ $(( ch / 4 % 2 )) = 1 ]; then ht40="[HT40+]"; else ht40="[HT40-]"; fi
    # noscan: no neighbour scan before taking 40/80 MHz. The router already holds this channel and
    # width, and the scan would take the one radio off the uplink's channel.
    wide="ht_capab=$ht40[SHORT-GI-20][SHORT-GI-40]
noscan=1"
    if [ "$w" -ge 80 ]; then
      wide="$wide
ieee80211ac=1
vht_capab=[SHORT-GI-80]
vht_oper_chwidth=1
vht_oper_centr_freq_seg0_idx=$(( (c - 5000) / 5 ))"
    fi
  fi
  ip addr replace "$addr" dev "$ap_if"
  # IPv6 too (router.nix: ADDR6, its dnsmasq conf announces it; NAT66 out of the uplink).
  [ -z "${ADDR6:-}" ] || ip -6 addr replace "$ADDR6" dev "$ap_if"
  for tier in "$wide" "# plain 802.11n 20 MHz (what it always ran)"; do
    cat > "$state_dir/hostapd.conf" <<EOF
interface=$ap_if
driver=nl80211
ssid=$ssid
hw_mode=$mode
channel=$ch
ieee80211n=1
$tier
wmm_enabled=1
auth_algs=1
wpa=2
wpa_key_mgmt=WPA-PSK
rsn_pairwise=CCMP
wpa_passphrase=$psk
EOF
    hostapd -B -P "$state_dir/hostapd.pid" "$state_dir/hostapd.conf" >"$state_dir/hostapd.log" 2>&1 && break
    tier=""
  done
  [ -n "$tier" ] || {
    why=$(tail -3 "$state_dir/hostapd.log" | tr '\n' ' ')
    # Only the channel itself (DFS radar channel, country rules) is remembered for 30 min;
    # anything else is retried on the next round.
    if grep -qiE 'not allowed|dfs|no-ir|no IR|disabled channel|could not select hw_mode|channel .* not' "$state_dir/hostapd.log"; then
      say "channel $ch refused for a hotspot: $why"; date +%s > "$state_dir/refused-$ch"
    else say "hotspot failed to start on channel $ch (retrying): $why"; fi
    share_down; return 1; }
  # What it runs, for the state line (sos-access).
  case "$tier" in *vht_oper_chwidth=1*) how="802.11ac 80 MHz" ;; *HT40*) how="802.11n 40 MHz" ;; *) how="802.11n 20 MHz" ;; esac
  echo "$how" > "$state_dir/share-mode"
  ip link set "$ap_if" up
  # DHCP + DNS for devices on it; --address: they reach the Pi as `mosh <hostname>` (--no-hosts:
  # /etc/hosts has it as 127.0.0.2).
  dnsmasq --pid-file="$state_dir/dnsmasq.pid" --conf-file="${DNSMASQ_CONF:-/dev/null}" --interface="$ap_if" --bind-dynamic \
    --except-interface=lo --dhcp-range="$prefix.10,$prefix.200,255.255.255.0,12h" \
    --dhcp-option=option:router,"$ip_addr" --dhcp-option=option:dns-server,"$ip_addr" \
    --dhcp-leasefile="$state_dir/leases" --no-hosts --no-resolv --server=9.9.9.9 --server=1.1.1.1 \
    --address=/"$(uname -n)"/"$ip_addr" || {
    say "DHCP for the hotspot failed"; share_down; return 1; }
  echo "$ch" > "$state_dir/share-chan"
  say "hotspot \"$ssid\" on channel $ch ($how) alongside the Wi-Fi (sharing its internet)"
}

since="" idle=0 # since: when the Wi-Fi uplink went (empty: there is one)
while true; do
  wif=$(wifi_if)
  freq=""; [ -n "$wif" ] && ! fallback_on && freq=$(uplink_freq "$wif")
  if [ -n "$freq" ]; then
    # Wi-Fi uplink: hotspot alongside it when that costs nothing.
    since=""; ch=$(chan_of "$freq")
    tether_up && { say "Wi-Fi is back: leaving the phone's internet"; "$tether" off >/dev/null 2>&1 || true; }
    if [ "$freq" -lt 5000 ] && [ "${ALLOW_24:-0}" != 1 ]; then
      share_present && { say "Wi-Fi moved to 2.4 GHz: hotspot off (protects Bluetooth)"; share_down; }
      setstate "off 2.4GHz uplink on 2.4 GHz (Bluetooth's band): hotspot off"
    elif refused "$ch"; then
      share_present && share_down
      setstate "off $ch the chip refuses a hotspot on channel $ch (DFS/country rules)"
    elif share_running && [ "$(share_chan)" = "$ch" ]; then
      setstate "share $ch alongside the Wi-Fi ($(cat "$state_dir/share-mode" 2>/dev/null)), sharing its internet"
    else
      share_present && { say "Wi-Fi changed channel: moving the hotspot to $ch"; share_down; }
      if share_up "$wif" "$ch"; then setstate "share $ch alongside the Wi-Fi ($(cat "$state_dir/share-mode" 2>/dev/null)), sharing its internet"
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
        setstate "fallback - no Wi-Fi: own hotspot ($n devices)"
        if [ "$idle" -ge 600 ]; then
          say "hotspot idle for 10 min: trying the known Wi-Fi networks for 1 min"
          "$hotspot" off; idle=0; since=$(( $(date +%s) + 60 - fallback ))
        fi
      fi
    elif [ -z "$wif" ]; then
      # No Wi-Fi radio at all (not yet probed, unplugged USB adapter): nothing to switch on.
      since=""; setstate "off - no Wi-Fi device"
    elif eth_up; then
      say "Ethernet and no Wi-Fi uplink: hotspot on the whole radio"; "$hotspot" on >/dev/null 2>&1 || true; since="" idle=0
    else
      # Meanwhile a phone's internet, if one shares it; the radio stays free for NetworkManager
      # to find known Wi-Fi (preferred, see above) until the hotspot takes it. Timed by the clock:
      # a round can wait on the phones.
      tether_up || pan_client || { "$tether" auto >/dev/null 2>&1 && say "no Wi-Fi: on the phone's internet (Bluetooth)"; } || true
      now=$(date +%s); since=${since:-$now}; waited=$((now - since))
      if tether_up; then how="on the phone's internet (Bluetooth), no Wi-Fi"; else how="no network"; fi
      setstate "searching - $how for ${waited}s (hotspot at ${fallback}s)"
      if { [ "$waited" -ge "$fallback" ] && ! wifi_connecting "$wif"; } || [ "$waited" -ge $((3 * fallback)) ]; then
        say "$how for ${waited}s: opening the hotspot"; "$hotspot" on >/dev/null 2>&1 || true; since="" idle=0
      fi
    fi
  fi
  [ "${ROUNDS:-0}" != 0 ] && { ROUNDS=$((ROUNDS - 1)); [ "$ROUNDS" = 0 ] && exit 0; }
  sleep "$interval"
done
