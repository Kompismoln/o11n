{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "o11n-logs";

  imports = [ ./timeout.nix ];
  globalTimeout = 180;

  nodes.machine = {
    imports = [
      ../../nixos/services/logs.nix
      ../../nixos/org/log-retention.nix
      ../../nixos/smtp-guard.nix
    ];
    _module.args.org = {
      logRetention = 14;
      service.logs.name = "logs";
      prefix = "fd00:1:2";
      prefix4 = "10.9";
    };

    users.users.logs = {
      isSystemUser = true;
      group = "logs";
      home = "/var/lib/logs";
      createHome = true;
    };
    users.groups.logs = { };
    users.users.app = {
      isSystemUser = true;
      uid = 1500;
      group = "logs";
    };
    o11n.smtpGuards.app = {
      uid = 1500;
      requiredBy = [ ];
    };

    services.openssh.enable = true;
    # Duplication: the fields of nixos/nginx.nix's log format that the summary reads.
    services.nginx = {
      enable = true;
      commonHttpConfig = ''
        log_format main escape=json '{"time_iso8601": "$time_iso8601", "status": "$status", "remote_addr": "$remote_addr", "remote_user": "$remote_user", "request_method": "$request_method", "request_uri": "$request_uri", "server_protocol": "$server_protocol", "host": "$host", "http_user_agent": "$http_user_agent", "upstream_status": "$upstream_status"}';
        access_log /var/log/nginx/access.log main;
      '';
      virtualHosts.localhost = {
        # Fact: on a listen without TLS, HTTP/2 is spoken to a client that starts with it.
        extraConfig = "http2 on;";
        locations = {
          "/".return = "404";
          "/app".proxyPass = "http://127.0.0.1:9";
          "= /login".return = "302 /";
        };
      };
    };
    systemd.services.keycloak = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        echo 'type=LOGIN_ERROR, ipAddress=0:0:0:0:0:0:0:1, error=invalid_user_credentials'
        echo 'neural.lua:1234: user=<> from unknown[fd00:1:2::7] port 50000:11: Bye'
      '';
    };
    # Fact: what each of these says is as the service it's named for logs it.
    systemd.services.dovecot = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        echo 'imap-login: Logged in: user=<alice@example.org>, method=PLAIN, rip=192.0.2.5, lip=10.0.2.15, mpid=12, TLS, session=<a1>'
      '';
    };
    systemd.services.postfix = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        echo '1A2B3C4D: client=unknown[192.0.2.6], sasl_method=PLAIN, sasl_username=bob@example.org'
        echo '1A2B3C4D: to=<carol@example.com>, relay=mx.example.com[192.0.2.8]:25, delay=1.2, delays=0.1/0/0.5/0.6, dsn=2.0.0, status=sent (250 ok)'
        echo '1A2B3C4E: to=<alice@example.org>, relay=mail.example.org[private/dovecot-lmtp], delay=0.1, dsn=2.0.0, status=sent (250 ok)'
        echo 'NOQUEUE: lost connection after CONNECT from localhost[::1]'
        echo 'NOQUEUE: lost connection after CONNECT from unknown[192.0.2.9]'
      '';
    };
    systemd.services.fail2ban = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        echo 'INFO Starting Fail2ban v1.1.1'
        echo "INFO Jail 'retired' started"
        echo 'INFO Exiting Fail2ban'
        echo 'INFO Starting Fail2ban v1.1.1'
        echo "INFO Jail 'sshd' started"
        echo "INFO Jail 'dovecot' started"
      '';
    };
    systemd.services."container@calendar" = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        echo 'Welcome to NixOS'
        echo 'calendar login: [   22.169908] mobilizon[450]: 17:44:59.395 request_id=GOZx [error] ** (FunctionClauseError) no function clause matching in Access.get/3'
        echo '[   22.170136] mobilizon[450]:     (elixir 1.18.5) lib/access.ex:320: Access.get("https://elsewhere.test/notes/1", "id", nil)'
        echo '[   23.000001] mobilizon_ctl[401]: 17:44:53.086 [info] == Running 20180109150000 Mobilizon.Repo.Migrations.Prerequites.up/0 forward'
        echo '[   24.456000] mobilizon[450]: 17:45:02.456 [warning] Mobilizon.Federation: actor not found'
      '';
    };
    systemd.services.crashing = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.coreutils}/bin/false";
    };
    environment.systemPackages = [
      pkgs.curl
      (pkgs.python3.withPackages (p: [ p.h2 ]))
    ];
  };

  testScript =
    let
      unparsed = pkgs.writeText "unparsed.py" ''
        import socket

        s = socket.create_connection(("127.0.0.1", 80))
        s.sendall(b"\x01\x02\r\n\r\n")
        s.recv(4096)
      '';
      pathless = pkgs.writeText "pathless.py" ''
        import socket

        import h2.config
        import h2.connection

        s = socket.create_connection(("127.0.0.1", 80))
        c = h2.connection.H2Connection(h2.config.H2Configuration(validate_outbound_headers=False))
        c.initiate_connection()
        c.send_headers(1, [(":method", "GET"), (":scheme", "http"), (":authority", "localhost")], end_stream=True)
        s.sendall(c.data_to_send())
        s.recv(65535)
      '';
    in
    ''
      import re

      machine.wait_for_unit("sshd.service")
      machine.wait_for_unit("nginx.service")
      machine.wait_until_succeeds("journalctl -u keycloak | grep -q LOGIN_ERROR")
      machine.wait_until_succeeds("journalctl -u container@calendar | grep -q 'actor not found'")
      machine.wait_until_succeeds("journalctl -u fail2ban | grep -q \"Jail 'dovecot' started\"")
      machine.wait_for_unit("app-smtp-guard.service")
      address = machine.succeed("ip -4 -o addr show dev eth1 | awk '{print $4}' | cut -d/ -f1").strip()
      machine.fail(f"runuser -u app -- bash -c 'exec 3<>/dev/tcp/{address}/25'")
      machine.succeed("sudo -u logs true")
      machine.succeed(
          "ssh-keygen -q -t ed25519 -N ''' -f /root/key",
          "install -d -m 700 -o logs -g logs /var/lib/logs/.ssh",
          "install -m 600 -o logs -g logs /root/key.pub /var/lib/logs/.ssh/authorized_keys",
      )
      ssh = "ssh -i /root/key -o BatchMode=yes -o StrictHostKeyChecking=no"

      machine.succeed("curl -s -A 'Scanner/1.0' http://localhost/wp-login.php")
      machine.succeed("curl -s http://localhost/app?secret=1")
      machine.succeed("curl -s -d x http://localhost/login")
      machine.succeed("python3 ${unparsed}", "python3 ${pathless}")
      machine.wait_until_succeeds("systemctl is-failed crashing.service")
      machine.fail("ssh -o BatchMode=yes -o StrictHostKeyChecking=no intruder@localhost true")

      with subtest("the summary reads the journal and nginx's log as the service"):
          summary = machine.succeed(f"{ssh} logs@localhost 1d")
          for part in ["===== machine since", "\njournal from ", "\nnginx from ",
                       "\ntcp 0.0.0.0:80 nginx.service\n", "--- units failed now\ncrashing.service\n",
                       "--- sshd: ", "Invalid user U", "--- sshd: users tried", "intruder",
                       "--- nginx: 5 requests", "localhost GET /wp-login.php",
                       " (no request line)\n", " localhost GET (no path, HTTP/2.0)\n",
                       "localhost GET /app upstream 502\n",
                       "neural.lua:1234: user=<> from unknown[IP] port N:11: Bye\n",
                       "--- nginx: sources of 4xx, with the user agent they sent most",
                       "--- container@calendar.service: warnings and errors, by kind\n",
                       "[error] ** (FunctionClauseError) no function clause matching in Access.get/3\n",
                       "[warning] Mobilizon.Federation: actor not found\n",
                       f"app-smtp-guard {address} 25\n",
                       "--- dovecot: logins, by user and source\n      1 alice@example.org 192.0.2.5\n",
                       "--- postfix: logins, by user and source\n      1 bob@example.org 192.0.2.6\n",
                       "--- postfix: mail sent on, by status and the recipient's domain\n      1 sent example.com\n--- ",
                       "NOQUEUE: lost connection after CONNECT from unknown[IP]\n",
                       "--- fail2ban: jails as it last started, and its stops\ndovecot sshd\n1 restarts, the longest down "]:
              assert part in summary, f"{part!r} isn't in:\n{summary}"
          for routine in ["Accepted publickey", "Server listening on", "session opened", "Welcome to NixOS",
                          "lib/access.ex", "Migrations.Prerequites", "from localhost[IP]"]:
              assert routine not in summary, f"{routine!r} is in:\n{summary}"
          for pattern in [r"--- sshd: \d+ lines, [1-9]\d* of them routine; the rest by kind\n",
                          r"--- sshd: accepted, by user and source\n +1 logs \S+ \(this host\)\n",
                          r"--- keycloak: sources of failures\n +1 ::1 \(this host\)\n",
                          r"\n +1 \S+ \(this host\) Scanner/1\.0\n",
                          r"--- nginx: logins that worked, [^\n]*\n +1 localhost POST /login \S+ \(this host\)\n",
                          r"--- units that failed, by unit\n(?: +\d+ \S+\n)* +1 crashing\.service\n",
                          r"\n +1 root as logs: \S*/bin/true\n"]:
              assert re.search(pattern, summary), f"{pattern!r} doesn't match:\n{summary}"
          machine.fail("su -s /bin/sh -c 'cat /etc/shadow' logs")

      with subtest("the ssh-key runs the summary alone"):
          refused = machine.fail(f"{ssh} logs@localhost 'cat /etc/shadow' 2>&1")
          assert "a span is a number" in refused, refused
          machine.succeed(f"{ssh} -f -N -L 9999:localhost:80 logs@localhost")
          machine.fail("curl -sf http://localhost:9999/")

      with subtest("nginx's logs past the retention go, a count's leftovers too, and the live ones stay"):
          d = "/var/log/nginx"
          machine.succeed(
              f"touch -d '-30 days' {d}/access.log {d}/error.log",
              f"for n in 1 3 27; do echo x | gzip > {d}/access.log.$n.gz; done",
              f"touch -d '-2 days' {d}/access.log.1.gz",
              f"touch -d '-15 days' {d}/access.log.3.gz",
              f"touch -d '-200 days' {d}/access.log.27.gz",
              "systemd-tmpfiles --clean",
          )
          machine.succeed(f"test -e {d}/access.log", f"test -e {d}/error.log", f"test -e {d}/access.log.1.gz")
          machine.fail(f"test -e {d}/access.log.3.gz")
          machine.fail(f"test -e {d}/access.log.27.gz")
          machine.succeed("grep -qx 'MaxRetentionSec=14d' /etc/systemd/journald.conf")
    '';
}
