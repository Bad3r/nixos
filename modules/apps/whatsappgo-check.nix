{ metaOwner, nixosAppHelpers, ... }:
let
  owner = metaOwner.username;
  daemonNode =
    { pkgs, ... }:
    {
      imports = [
        (nixosAppHelpers.getApp "landrun")
        (nixosAppHelpers.getApp "whatsappgo")
      ];
      _module.args = { inherit metaOwner; };
      boot.kernelPackages = pkgs.linuxPackages_latest;
      services.resolved.enable = true;
      programs.whatsappgo.extended = {
        enable = true;
        package = pkgs.callPackage ../../packages/whatsappgo { };
      };
    };
in
{
  perSystem = { pkgs, ... }: {
    checks.whatsappgo-isolation = pkgs.testers.runNixOSTest {
      name = "whatsappgo-isolation";
      nodes.warp =
        { lib, ... }:
        {
          imports = [ daemonNode ];
          options.programs.cloudflare-warp.extended.enable = lib.mkEnableOption "WARP";
          config.programs.cloudflare-warp.extended.enable = true;
        };
      nodes.machine = {
        imports = [ daemonNode ];
        virtualisation = {
          memorySize = 3072;
          cores = 2;
        };
        users.users.${owner} = {
          isNormalUser = true;
          inherit (metaOwner) uid;
          extraGroups = [ "wheel" ];
          linger = true;
        };
        security.sudo-rs.enable = true;
        services.pipewire = {
          enable = true;
          pulse.enable = true;
        };
      };

      testScript = ''
        from datetime import timedelta
        import json
        import shlex

        # warp-svc replaces /etc/resolv.conf by rename once the daemon runs.
        warp.start()
        warp.wait_for_unit("whatsappgo.service")
        warp.wait_for_file("/run/whatsappgo/whatsappd.sock")
        warp.succeed("printf 'nameserver 127.0.0.42\\n' > /etc/resolv.conf.new && mv /etc/resolv.conf.new /etc/resolv.conf")
        error = warp.fail("whatsappctl call connection.connect 2>&1", timeout=timedelta(seconds=15))
        assert "127.0.2.2:53" in error or "127.0.2.3:53" in error, error
        warp.shutdown()

        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.wait_for_unit("whatsappgo.service")
        owner = "runuser -u ${owner} -- "
        transfer = "/var/lib/whatsappgo-transfer"
        db = "/var/lib/whatsappgo/device.db"
        rpc = "/run/whatsappgo/whatsappd.sock"
        machine.wait_for_file(rpc)
        machine.succeed(f"test -s {db}")
        machine.fail(owner + f"cat {db}")
        machine.fail(owner + f"${pkgs.socat}/bin/socat - UNIX-CONNECT:{rpc} </dev/null")
        machine.fail(owner + "setsid -w whatsappctl status </dev/null", timeout=timedelta(seconds=10))
        machine.fail("command -v whatsappd", "command -v whatsappmcp")
        assert not json.loads(machine.succeed("whatsappctl status"))["logged_in"]
        # Replace the stub after Landrun starts. A closed loopback port identifies
        # the new resolver in Go's lookup error without sending traffic off the VM.
        machine.succeed("systemctl freeze systemd-resolved.service")
        stub = "/run/systemd/resolve/stub-resolv.conf"
        machine.succeed(f"echo 'nameserver 127.0.0.42' > {stub}.new && mv {stub}.new {stub}")
        machine.succeed("grep -Fx 'nameserver 127.0.0.42' /etc/resolv.conf")
        error = machine.fail("whatsappctl call connection.connect 2>&1", timeout=timedelta(seconds=15))
        machine.succeed("systemctl thaw systemd-resolved.service")
        assert "127.0.0.42:53" in error, error
        machine.succeed("echo '{}' | whatsappctl call preferences.get -")
        # A command that does not read its input leaves it to the caller, and does not wait for its end.
        machine.succeed("echo rest | (whatsappctl status >/dev/null; cat) | grep -Fx rest")
        machine.succeed("echo rest | (whatsappctl search send >/dev/null || true; cat) | grep -Fx rest")
        machine.succeed("mkfifo /tmp/open && exec 3<>/tmp/open && timeout 20 whatsappctl status < /tmp/open")
        # A real sudo prompt must follow EOF on the same pseudo-terminal.
        machine.succeed("echo '${owner}:vm-only-pass' | chpasswd")
        interactive = r"""
          set timeout 10
          spawn whatsappctl call preferences.get -
          expect {
            "Password:" { exit 1 }
            "Ctrl-D" {}
            default { exit 2 }
          }
          send -- "{}\r"
          expect -timeout 1 {
            "Password:" { exit 1 }
            eof { exit 2 }
            timeout {}
          }
          send -- "\004"
          expect {
            "Password:" {}
            default { exit 3 }
          }
          send -- "vm-only-pass\r"
          expect {
            "disable_link_previews" {}
            default { exit 4 }
          }
          expect eof
          exit [lindex [wait] 3]
        """
        machine.succeed(owner + "${pkgs.expect}/bin/expect -c " + shlex.quote(interactive), timeout=timedelta(seconds=30))
        machine.succeed("whatsappctl search 'private test phrase'")
        machine.fail("journalctl --no-pager | grep -F 'private test phrase'")
        methods = machine.succeed("whatsappctl discover")
        for method in ["profile.export", "update.check", "update.download", "bugreport.submit"]:
            assert method not in methods
            machine.fail(f"whatsappctl call {method}")

        def call(method, **params):
            return "whatsappctl call " + method + " " + shlex.quote(json.dumps(params))

        machine.succeed(owner + f"sh -c 'umask 077 && echo {{}} > /home/${owner}/private.json && mv /home/${owner}/private.json {transfer}/in'")
        assert machine.succeed(f"stat -c '%a %U:%G' {transfer}/in").strip() == "600 ${owner}:users"
        machine.succeed(f"whatsappctl call preferences.get @{transfer}/in")
        result = machine.fail(call("profile.set_photo", path=transfer + "/in") + " 2>&1")
        assert "640" in result and "JPEG" in result, result

        machine.succeed(owner + f"sh -c 'echo {{}} > /tmp/cross-fs.json && chmod 0640 /tmp/cross-fs.json && mv /tmp/cross-fs.json {transfer}/moved.json'")
        assert machine.succeed(f"stat -c '%a %U:%G' {transfer}/moved.json").strip() == "640 ${owner}:users"
        machine.succeed(f"whatsappctl call preferences.get @{transfer}/moved.json")

        machine.fail(f"runuser -u whatsappgo -- test -r {transfer}/in")
        machine.fail("runuser -u whatsappgo -- ls /run/whatsappgo-transfer")
        machine.succeed(
            "systemd-run --quiet --wait --pipe --collect --uid=whatsappgo -p ProtectSystem=strict "
            f"-p BindPaths=/run/whatsappgo-transfer/mount:{transfer} cat {transfer}/in"
        )
        machine.fail(
            "systemd-run --quiet --wait --pipe --collect --uid=whatsappgo -p ProtectSystem=strict "
            f"-p BindPaths=/run/whatsappgo-transfer/mount:{transfer} chmod 0777 {transfer}"
        )

        machine.succeed("runuser -u whatsappgo -- sh -c 'echo {} > /var/cache/whatsappgo-ui/other.json'")
        machine.fail("whatsappctl call preferences.get @/var/cache/whatsappgo-ui/other.json")

        machine.succeed(call("chat.export", chat_jid="test", path=transfer + "/out"))
        machine.succeed(owner + f"cat {transfer}/out")
        assert machine.succeed(f"stat -c '%a %U:%G' {transfer}/out").strip() == "600 ${owner}:users"

        machine.succeed(owner + f"ln -s {db} {transfer}/link")
        before = machine.succeed(f"sha256sum {db}")
        for path in [db, transfer + "/link", transfer + "/../whatsappgo/device.db"]:
            machine.fail(call("chat.export", chat_jid="test", path=path, replace=True))
            machine.fail("whatsappctl call preferences.get @" + path)
            result = machine.fail(call("profile.set_photo", path=path) + " 2>&1")
            assert "outside WhatsAppGo" in result or "path escapes" in result, result
        assert before == machine.succeed(f"sha256sum {db}")
        machine.succeed(call("preferences.set", name="download_video", value=False))
        machine.succeed("systemctl restart whatsappgo")
        machine.wait_for_file(rpc)
        prefs = json.loads(machine.succeed("whatsappctl call preferences.get"))
        assert prefs["disable_link_previews"] and not prefs["download_video"]
        machine.succeed("systemctl restart whatsappgo-transfer")
        machine.wait_for_file(rpc)
        machine.succeed(f"whatsappctl call preferences.get @{transfer}/in")

        runtime = "/run/user/${toString metaOwner.uid}"
        machine.wait_for_unit("user@${toString metaOwner.uid}.service")
        machine.wait_for_file(runtime + "/pulse/native", timeout=timedelta(seconds=15))
        machine.succeed(
            "systemd-run --quiet --wait --pipe --collect --uid=whatsappgo -p ProtectHome=yes "
            f"-p BindReadOnlyPaths={runtime}/pulse/native:/run/whatsappgo-pulse "
            "${pkgs.pulseaudio}/bin/pactl --server=unix:/run/whatsappgo-pulse info",
            timeout=timedelta(seconds=15),
        )
        connected = "ss -xnp | grep -F /run/whatsappgo/whatsappd.sock | grep -F ESTAB"
        xauthority = "/home/${owner}/.Xauthority"
        xwininfo = "${pkgs.xwininfo}/bin/xwininfo -root -tree"
        machine.succeed(owner + f"sh -c '${pkgs.xauth}/bin/xauth -f {xauthority} add :1 . $(${pkgs.util-linux}/bin/mcookie)'")
        machine.succeed(owner + f"${pkgs.xvfb}/bin/Xvfb :1 -auth {xauthority} -nolisten tcp >/tmp/xvfb.log 2>&1 &")
        machine.wait_for_file("/tmp/.X11-unix/X1")
        machine.fail(f"runuser -u whatsappgo -- env DISPLAY=:1 {xwininfo}")
        entry = "/run/current-system/sw/share/applications/org.whatsappgo.Desktop.desktop"
        machine.succeed(f"grep -Fx Terminal=false {entry}")
        desktop = machine.succeed(f"sed -n 's/^Exec=//p' {entry}").strip()
        for display in [":1", ":1.0"]:
            x11 = f"DISPLAY={display} XAUTHORITY={xauthority} "
            machine.succeed(owner + f"env {x11}setsid -w {desktop} </dev/null >/tmp/gui-x11.log 2>&1 &")
            xdotool = x11 + "${pkgs.xdotool}/bin/xdotool "
            machine.succeed(
                xdotool + "search --sync --onlyvisible --name '^WhatsAppGo [(]sudo[)]$' windowfocus --sync type vm-only-pass",
                timeout=timedelta(seconds=15),
            )
            machine.succeed(xdotool + "key Return")
            machine.wait_until_succeeds(x11 + f"{xwininfo} | grep -i whatsapp", timeout=timedelta(seconds=15))
            machine.wait_until_succeeds(connected, timeout=timedelta(seconds=10))
            machine.succeed("systemctl stop $(systemctl list-units --plain --no-legend 'run-*.service' | cut -d' ' -f1)")
            machine.wait_until_fails(connected, timeout=timedelta(seconds=10))
        machine.succeed("rm -f /run/whatsappgo-ui/whatsappgo/ui-default.sock")

        machine.succeed(owner + f"env XDG_RUNTIME_DIR={runtime} ${pkgs.weston}/bin/weston --backend=headless --socket=wayland-1 --idle-time=0 >/tmp/weston.log 2>&1 &")
        machine.wait_until_succeeds(f"test -S {runtime}/wayland-1 || (cat /tmp/weston.log >&2; exit 1)", timeout=timedelta(seconds=12))
        machine.succeed("WAYLAND_DISPLAY=wayland-1 whatsappgo >/tmp/gui.log 2>&1 &")
        machine.wait_until_succeeds("test -S /run/whatsappgo-ui/whatsappgo/ui-default.sock || { cat /tmp/gui.log >&2; exit 1; }", timeout=timedelta(seconds=12))
        machine.wait_until_succeeds(connected, timeout=timedelta(seconds=10))
        machine.succeed("systemctl restart whatsappgo")
        machine.wait_until_succeeds(connected, timeout=timedelta(seconds=10))
        machine.succeed("sleep 2; " + connected + " || (cat /tmp/gui.log; exit 1)")
      '';
    };
  };
}
