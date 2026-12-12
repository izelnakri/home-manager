# sos-uplink: the Pi's way out. Every route it has to the internet (Wi-Fi and its network, a
# phone over USB or Bluetooth, Ethernet), each tried with a real request, the one in use first;
# then whom it shares that with (its hotspot, its Bluetooth network, the USB-C cable).
#
#   sos-uplink          the list
#   sos-uplink --line   one line (the unlock prompt shows it: online before the disk is open?)
#
# SOS_UPLINK_URL: what "online" fetches (default: Android's own check, answers 204); tests point
# it at a fake internet.
{ writeShellApplication, coreutils, iproute2, gawk, gnugrep, curl, networkmanager }:
writeShellApplication {
  name = "sos-uplink";
  runtimeInputs = [ coreutils iproute2 gawk gnugrep curl networkmanager ];
  text = ''
    url=''${SOS_UPLINK_URL:-http://connectivitycheck.gstatic.com/generate_204}
    line="" wait=5; [ "''${1:-}" = --line ] && line=1 wait=2 # (the prompt waits for it: 2 s a link)
    # What a link is, from its name and driver.
    kind() {
      local dev=$1 drv at
      drv=$(basename "$(readlink -f "/sys/class/net/$dev/device/driver" 2>/dev/null)" 2>/dev/null || true)
      # A phone's network: the Pi's address on it too. The phone can't resolve izels-pi4 there
      # (its own DNS), but reaches that address: ssh -p 2222 unlock@ it, before unlocking.
      at=$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{ sub(/\/.*/, "", $4); print $4; exit }')
      case $dev in
        bnep* | bt*) echo "a phone over Bluetooth (its tethering; the Pi is ''${at:-?} there)"; return ;;
        wl*)
          echo "Wi-Fi \"$(nmcli -g GENERAL.CONNECTION dev show "$dev" 2>/dev/null || echo "?")\""; return ;;
      esac
      case $drv in
        rndis_host | cdc_ncm | cdc_ether | ipheth) echo "a phone over USB (its USB tethering; the Pi is ''${at:-?} there)" ;;
        *) echo "Ethernet ($dev)" ;;
      esac
    }
    # Its default routes, best (lowest metric) first; Tailscale's isn't a way out.
    mapfile -t routes < <(ip -4 route show default | grep -v tailscale |
      awk '{ m = 0; for (i = 1; i < NF; i++) { if ($i == "dev") d = $(i + 1); if ($i == "metric") m = $(i + 1) } print m, d }' |
      sort -n | awk '{ print $2 }')
    # Through that link itself (bound to it: by address, the kernel could still route the request
    # out of another link).
    ok() { code=$(curl -s -o /dev/null -m "$wait" --interface "$1" -w '%{http_code}' "$url" 2>/dev/null || true); [[ $code == [23]?? ]]; }
    if [ -n "$line" ]; then
      for dev in "''${routes[@]}"; do
        if ok "$dev"; then echo "Online: via $(kind "$dev")."; exit 0; fi
      done
      if [ "''${#routes[@]}" -gt 0 ]; then echo "Not online: $(kind "''${routes[0]}") has no internet now."
      else echo "Not online: no Wi-Fi it knows here. A phone can share its own: USB, Bluetooth or Wi-Fi tethering."; fi
      exit 0
    fi
    echo "izels-pi4's way out, the one in use first:"
    if [ "''${#routes[@]}" = 0 ]; then
      echo "  none: no Wi-Fi it knows here, no Ethernet, no phone sharing its internet."
      echo "  A phone can share its own: USB tethering (a USB-A-to-C cable), Bluetooth tethering, or"
      echo "  its Wi-Fi hotspot (join it once: sos-wifi)."
    fi
    for dev in "''${routes[@]}"; do
      if ok "$dev"; then s="online"; else s="NO internet through it"; fi
      printf '  %-44s %s\n' "$(kind "$dev")" "$s"
    done
    # Whom it shares that with (each a NAT, as long as there's a way out above).
    shared=""
    for i in uap0:hotspot pan0:Bluetooth usb0:USB-C; do
      dev=''${i%%:*}
      ip -4 addr show "$dev" 2>/dev/null | grep -q inet && shared="$shared, ''${i#*:} ($dev)"
    done
    echo "Shared with whoever is on: ''${shared:+''${shared#, }}''${shared:-nothing (no hotspot, Bluetooth network or USB-C link up)}"
  '';
}
