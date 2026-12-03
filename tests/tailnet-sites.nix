# Fast tier (KVM, ~1 min; runs natively on the Pi too): modules/tailnet-sites.nix end to end.
# "server" plays the Pi (its eth1 stands in for tailscale0); "client" plays any tailnet device
# whose DNS for *.izels-pi4 goes to the server, exactly what Split DNS does. The client resolves
# the names, follows them to the right services, and nothing else is answered.
#
#   nix build .#checks.<system>.tailnet-sites -L
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "tailnet-sites";

  nodes.server = { pkgs, ... }: {
    imports = [ ../modules/tailnet-sites.nix ];
    networking.hostName = "izels-pi4";
    tailnetSites = {
      enable = true;
      interface = "eth1";
      hotspotAddress = "10.42.4.1";
      sites = {
        dashboard = { description = "status"; aliases = [ "status" ]; upstream = "http://127.0.0.1:8090"; };
        # As on the Pi: logins only over Tailscale. The client here isn't (192.168.1.x).
        shell = { description = "terminal"; upstream = "http://127.0.0.1:7681"; tailnetOnly = true; };
        desktop = {
          description = "noVNC";
          tailnetOnly = true;
          root = "${pkgs.novnc}/share/webapps/novnc";
          index = "/vnc.html?autoconnect=true&path=websockify";
          websockets."/websockify" = "127.0.0.1:5901";
        };
      };
    };
    services.ttyd = { enable = true; interface = "lo"; port = 7681; writeable = true; };
    environment.systemPackages = [ pkgs.curl ];
    # Stand-in for the dashboard: a page with a marker.
    systemd.services.dashboard = {
      wantedBy = [ "multi-user.target" ];
      script = ''
        mkdir -p /run/dash && echo "dashboard-marker" > /run/dash/index.html
        exec ${pkgs.darkhttpd}/bin/darkhttpd /run/dash --addr 127.0.0.1 --port 8090
      '';
    };
  };

  nodes.client = { pkgs, lib, ... }: {
    # Split DNS, in a VM: this device asks the server for *.izels-pi4.
    networking.nameservers = lib.mkForce [ "192.168.1.2" ];
    environment.systemPackages = [ pkgs.dnsutils pkgs.curl ];
  };

  testScript = ''
    start_all()
    server.wait_for_unit("caddy.service")
    server.wait_for_unit("tailnet-sites-dns.service")
    server.wait_for_unit("ttyd.service")
    server.wait_for_open_port(8090)
    ip = server.succeed("ip -4 -o addr show dev eth1 | awk '{ sub(\"/.*\", \"\", $4); print $4 }'").strip()
    assert ip == "192.168.1.2", ip
    client.wait_for_unit("multi-user.target")

    with subtest("DNS: every *.izels-pi4 name points at the server; nothing else is answered"):
        for name in ["izels-pi4", "dashboard.izels-pi4", "status.izels-pi4", "anything.izels-pi4"]:
            client.wait_until_succeeds(f"test \"$(dig +short {name} @{ip})\" = {ip}", timeout=30)
        client.succeed(f"dig github.com @{ip} | grep -q -E 'status: (REFUSED|SERVFAIL)'")

    with subtest("names lead to their services (normal resolver, as browsers do)"):
        # (to a file first: grep -q stops reading early and curl then fails with "write error")
        client.succeed("curl -sf -o /tmp/d http://dashboard.izels-pi4/ && grep -q dashboard-marker /tmp/d")
        client.succeed("curl -sf -o /tmp/s http://status.izels-pi4/ && grep -q dashboard-marker /tmp/s")

    with subtest("logins (tailnetOnly) refuse other networks on every path; the machine itself gets in"):
        for url in ["http://shell.izels-pi4/", "http://desktop.izels-pi4/", "http://desktop.izels-pi4/vnc.html",
                    "http://desktop.izels-pi4/websockify"]:
            code = client.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' {url}")
            assert code == "403", f"{url}: {code}"
        server.succeed("curl -sf -o /tmp/t http://shell.izels-pi4/ && grep -qi ttyd /tmp/t")
        loc = server.succeed("curl -s -o /dev/null -w '%{redirect_url}' http://desktop.izels-pi4/")
        assert "vnc.html?autoconnect=true" in loc, loc
        server.succeed("curl -sf -o /tmp/v http://desktop.izels-pi4/vnc.html && grep -qi novnc /tmp/v")
        # /websockify goes to the VNC WebSocket (not the static files): nothing listens there in
        # the VM, so the proxy answers 502 instead of the file server's 404.
        code = server.succeed("curl -s -o /dev/null -w '%{http_code}' http://desktop.izels-pi4/websockify")
        assert code == "502", code

    with subtest("start page lists every site; also reached by plain IP"):
        page = client.succeed("curl -sf http://izels-pi4/")
        for name in ["dashboard.izels-pi4", "shell.izels-pi4", "desktop.izels-pi4", "status.izels-pi4"]:
            assert name in page, f"{name} missing from the start page"
        client.succeed(f"curl -sf -o /tmp/i http://{ip}/ && grep -q dashboard.izels-pi4 /tmp/i")

    with subtest("the server itself and its hotspot devices resolve the names too"):
        server.succeed("getent hosts shell.izels-pi4 | grep -q 127.0.0.1")
        server.succeed("grep -q 'address=/izels-pi4/10.42.4.1' /etc/NetworkManager/dnsmasq-shared.d/tailnet-sites.conf")
  '';
}
