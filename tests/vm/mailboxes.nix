{
  pkgs,
  o11nInputs,
  outputs,
}:
let
  inherit (pkgs) lib;
  inherit (outputs) org;
  inherit (org.user) admin alice;
  inherit (org.app) auth;
  reports = org.app.mail;
  shared = import ./mail-org.nix { inherit pkgs o11nInputs outputs; };
  inherit (shared)
    fqdn
    tls
    inventorySecrets
    principal
    ;
  login = entity: entity.principal.mail.address;

  # Fact: the mail server's name, as the internet's DNS would answer it.
  resolving =
    { nodes, ... }:
    {
      networking.hosts.${nodes.mx.networking.primaryIPAddress} = [ fqdn ];
      security.pki.certificateFiles = [ "${tls}/ca.crt" ];
    };

  # Fact: a receiver's aggregate report on domain, gzipped as most are, of mail from ip; without a date, it's dated as
  # the test saves it, so that the retention doesn't age it out of a run.
  report =
    name:
    {
      ip,
      spf,
      dkim ? "pass",
      domain ? "example.com",
      date ? null,
    }:
    pkgs.runCommand "${name}.eml" { nativeBuildInputs = [ pkgs.gzip ]; } ''
      cat >report.xml <<'EOF'
      <?xml version="1.0" encoding="UTF-8" ?>
      <feedback xmlns="urn:ietf:params:xml:ns:dmarc-2.0">
        <report_metadata><org_name>receiver.test</org_name><report_id>${name}</report_id></report_metadata>
        <policy_published><domain>${domain}</domain><p>reject</p></policy_published>
        <record>
          <row><source_ip>${ip}</source_ip><count>2</count>
            <policy_evaluated><disposition>none</disposition><dkim>${dkim}</dkim><spf>${spf}</spf></policy_evaluated>
          </row>
          <identifiers><header_from>${domain}</header_from></identifiers>
        </record>
      </feedback>
      EOF
      gzip report.xml
      {
        printf 'From: dmarc@receiver.test\nTo: ${login reports}\n${
          lib.optionalString (date != null) "Date: ${date}\\n"
        }Subject: Report domain: ${domain} %s\n' ${name}
        printf 'MIME-Version: 1.0\nContent-Type: application/gzip; name="%s.xml.gz"\nContent-Transfer-Encoding: base64\n\n' ${name}
        base64 report.xml.gz
      } >$out
    '';
in
pkgs.testers.runNixOSTest {
  name = "o11n-mailboxes";

  imports = [ ./timeout.nix ];
  globalTimeout = 600;

  node.specialArgs = { inherit org o11nInputs; };

  nodes = {
    mx = {
      imports = [
        inventorySecrets
        resolving
        shared.mailserver
        ../../nixos/preserve.nix
        ../../nixos/org/fail2ban.nix
        shared.mailApp
        (principal reports)
      ];
      _module.args.host = org.host.mx;
      networking.firewall.allowedTCPPorts = [ 993 ];
      # Fact: a jail named as long as wordpress-klarabergkonsult, whose iptables chain would be refused.
      services.fail2ban.jails.wordpress-klarabergkonsult.settings.filter = "sshd";
      # Fact: the principals' passwords, which the test logs in with.
      sops.secrets = lib.genAttrs' [ admin alice auth ] (
        entity: lib.nameValuePair "${entity.name}/mail" { inherit (entity.secrets) sopsFile; }
      );
    };

    client = {
      imports = [ resolving ];
      environment.systemPackages = [ pkgs.curl ];
    };
  };

  testScript =
    { nodes, ... }:
    let
      mx = nodes.mx.networking.primaryIPAddress;
      clean = report "clean" {
        ip = "192.0.2.9";
        spf = "fail";
      };
      trouble = report "trouble" {
        ip = mx;
        spf = "fail";
      };
      loose = report "loose" {
        ip = "192.0.2.10";
        spf = "pass";
      };
      hosted = report "hosted" {
        ip = "192.0.2.11";
        spf = "pass";
        domain = "example.org";
      };
      shared = report "shared" {
        ip = "192.0.2.12";
        spf = "pass";
        dkim = "fail";
        domain = "example.org";
      };
      old = report "old" {
        ip = mx;
        spf = "pass";
        date = "Mon, 01 Jan 2024 00:00:00 +0000";
      };
      noise = pkgs.writeText "noise.eml" ''
        From: someone@receiver.test
        To: ${login reports}
        Subject: Not a report

        hello
      '';
    in
    ''
      import re

      def password(entity):
          return mx.succeed(f"cat /run/secrets/{entity}/mail").strip()

      def imap(entity, address, path, *args):
          """What curl says logged in to imaps as the principal."""
          return (
              f"curl -sS --fail -u '{address}:{password(entity)}' 'imaps://${fqdn}/{path}' "
              + " ".join(args)
          )

      def mails(address, query):
          return mx.succeed(f"doveadm search -u {address} {query} | wc -l").strip()

      start_all()
      mx.wait_for_unit("postfix.service")
      mx.wait_for_unit("dovecot.service")
      mx.wait_for_open_unix_socket("/run/rspamd/rspamd-milter.sock")

      with subtest("each domain with a mailbox has a postmaster, the admin"):
          mx.succeed("printf 'Subject: to postmaster\\n\\nhello\\n' | sendmail postmaster@example.com")
          mx.wait_until_succeeds("doveadm search -u ${login admin} header subject 'to postmaster' | grep -q .", timeout=60)

      with subtest("alice reads the admin's mailboxes as Shared.admin under her own login, and no one else does"):
          mx.wait_for_unit("mail-readers.service")
          listed = client.succeed(imap("alice", "${login alice}", "", "-X 'LIST \"\" \"*\"'"))
          assert re.search(r'"?Shared\.admin"?\r?$', listed, re.M), listed
          assert re.search(r'"?Shared\.admin\.Archive"?\r?$', listed, re.M), listed
          message = client.succeed(imap("alice", "${login alice}", "Shared.admin/;UID=1"))
          assert "to postmaster" in message, message
          # Fact: Dovecot takes a STORE of a flag the login has no right to, and leaves the flag as it was.
          client.execute(imap("alice", "${login alice}", "Shared.admin", "-X 'UID STORE 1 +FLAGS (\\Deleted)'"))
          flags = mx.succeed("doveadm fetch -u ${login admin} flags mailbox INBOX uid 1")
          assert "Deleted" not in flags, flags
          listed = client.succeed(imap("auth", "${login auth}", "", "-X 'LIST \"\" \"*\"'"))
          assert "Shared" not in listed, listed
          client.fail(imap("auth", "${login auth}", "Shared.admin/;UID=1"))

      with subtest("the admin's mailboxes grant the readers the org declares alone"):
          for mailbox in ["INBOX", "Archive"]:
              mx.succeed(f"doveadm acl set -u ${login admin} {mailbox} user=${login auth} lookup read")
          mx.succeed("systemctl restart mail-readers.service")
          for mailbox in ["INBOX", "Archive"]:
              granted = mx.succeed(f"doveadm acl get -u ${login admin} {mailbox}")
              assert "${login auth}" not in granted, granted
          client.succeed(imap("alice", "${login alice}", "Shared.admin/;UID=1"))
          client.fail(imap("auth", "${login auth}", "Shared.admin.Archive", "-X 'UID SEARCH ALL'"))

      def webmail(address, secret):
          """The status and redirect of a login to webmail, as a browser would."""
          jar = "/tmp/jar"
          client.succeed(f"rm -f {jar}")
          page = client.succeed(f"curl -sS --fail -c {jar} -b {jar} https://${fqdn}/")
          found = re.search(r'name="_token" value="([^"]+)"', page)
          assert found, page
          token = found.group(1)
          return client.succeed(
              f"curl -sS -c {jar} -b {jar} -o /dev/null -w '%{{http_code}} %{{redirect_url}}'"
              f" -d _task=login -d _action=login -d _timezone=UTC -d _url= -d _token={token}"
              f" --data-urlencode _user={address} --data-urlencode '_pass={secret}' 'https://${fqdn}/?_task=login'"
          )

      with subtest("a principal logs in to webmail with its mail password, and sees the mailboxes it reads"):
          mx.wait_for_unit("phpfpm-roundcube.service")
          mx.wait_for_unit("nginx.service")
          said = webmail("${login alice}", password("alice"))
          assert said.startswith("302 ") and "_task=mail" in said, said
          page = client.succeed("curl -sS --fail -b /tmp/jar 'https://${fqdn}/?_task=mail&_mbox=INBOX'")
          assert '"Shared.admin.Archive"' in page, page

      with subtest("failed webmail logins are counted against the client by roundcube-auth"):
          for _ in range(3):
              said = webmail("${login alice}", "wrong")
              assert said.startswith("401 "), said
          mx.wait_until_succeeds(
              "fail2ban-client status roundcube-auth | grep -q 'Total failed:\\s*3'", timeout=30
          )

      with subtest("a session that ends without a login after AUTH is counted by postfix-auth-slow, on smtp and submission"):
          client.execute(
              "(sleep 1; printf 'EHLO client\\r\\n'; sleep 1; printf 'AUTH PLAIN AGFsaWNlAHdyb25n\\r\\n'; sleep 1;"
              " printf 'QUIT\\r\\n') | curl -sS --max-time 10 telnet://${fqdn}:25"
          )
          client.fail(
              "curl -sS --fail --ssl-reqd --max-time 10 -u '${login alice}:wrong' --mail-from '${login alice}'"
              " --mail-rcpt '${login alice}' -T /dev/null smtp://${fqdn}:587"
          )
          mx.wait_until_succeeds(
              "fail2ban-client status postfix-auth-slow | grep -q 'Total failed:\\s*2'", timeout=30
          )

      with subtest("each jail's ban reaches the firewall"):
          jails = mx.succeed("fail2ban-client status | sed -n 's/.*Jail list:\\s*//p'").replace(",", " ").split()
          assert jails, "no jails"
          for jail in jails:
              mx.succeed(f"fail2ban-client set {jail} banip 192.0.2.77")
              mx.succeed(f"${pkgs.nftables}/bin/nft list set inet f2b-table addr-set-{jail} | grep -qF 192.0.2.77")
              mx.succeed(f"fail2ban-client set {jail} unbanip 192.0.2.77")

      with subtest("an address banned five times in a day is banned from every port by recidive"):
          for _ in range(5):
              mx.succeed("fail2ban-client set dovecot banip 192.0.2.78")
              mx.succeed("fail2ban-client set dovecot unbanip 192.0.2.78")
          mx.wait_until_succeeds("fail2ban-client get recidive banned | grep -qF 192.0.2.78", timeout=60)
          mx.succeed("${pkgs.nftables}/bin/nft list set inet f2b-table addr-set-recidive | grep -qF 192.0.2.78")
          mx.succeed("${pkgs.nftables}/bin/nft list table inet f2b-table | grep addr-set-recidive | grep -v dport | grep -q reject")

      with subtest("dmarc-reports archives a clean report, flags trouble and what isn't a report, prunes the old"):
          def save(mailbox, eml):
              mx.succeed(
                  f"{{ grep -q '^Date:' {eml} || echo \"Date: $(date -R)\"; cat {eml}; }}"
                  f" | doveadm save -u ${login reports} -m {mailbox}"
              )

          for eml in ["${clean}", "${trouble}", "${loose}", "${hosted}", "${shared}", "${noise}"]:
              save("INBOX", eml)
          save("Archive", "${old}")
          mx.fail("systemctl start mail-dmarc-reports.service")
          assert mails("${login reports}", "mailbox Archive subject clean") == "1"
          assert mails("${login reports}", "mailbox Archive subject hosted") == "1"
          assert mails("${login reports}", "mailbox Archive subject old") == "0"
          assert mails("${login reports}", "mailbox INBOX flagged") == "4"
          assert mails("${login reports}", "mailbox INBOX") == "4"
          said = mx.succeed("journalctl -u mail-dmarc-reports.service")
          assert "receiver.test's report trouble on example.com: 2 from ${mx}, ${fqdn}'s, fail SPF as example.com" in said, said
          assert "receiver.test's report loose on example.com: 2 from 192.0.2.10 pass SPF as example.com, which only ${fqdn} is to" in said, said
          assert "receiver.test's report shared on example.org: 2 from 192.0.2.12 pass SPF but not DKIM as example.org, whose SPF lets 192.0.2.12 send as it" in said, said
          assert "holds no DMARC report: Not a report" in said, said

      with subtest("the admin hears of what's flagged, which isn't read again"):
          mx.wait_until_succeeds(
              "doveadm search -u ${login admin} header subject 'mx: mail-dmarc-reports.service failed' | grep -q .", timeout=60
          )
          body = mx.succeed("doveadm fetch -u ${login admin} text.utf8 header subject 'mx: mail-dmarc-reports.service failed'")
          assert "fail SPF as example.com" in body, body
          mx.succeed("systemctl start mail-dmarc-reports.service")

      with subtest("alice manages the reports' mailboxes as Shared.dmarc-reports, with the rights the org declares"):
          mx.succeed("doveadm acl set -u ${login reports} Archive user=${login alice} lookup read")
          mx.succeed("systemctl restart mail-readers.service")
          granted = mx.succeed("doveadm acl get -u ${login reports} Archive")
          assert re.search(r"user=${login alice}\s.*\bexpunge\b", granted), granted

          def uid(subject):
              return mx.succeed(f"doveadm search -u ${login reports} mailbox INBOX subject {subject}").split()[1]

          def flags(subject):
              return mx.succeed(f"doveadm fetch -u ${login reports} flags mailbox INBOX subject {subject}")

          inbox = "Shared.dmarc-reports"
          client.succeed(imap("alice", "${login alice}", inbox, f"-X 'UID STORE {uid('loose')} +FLAGS (\\Answered)'"))
          assert "Answered" in flags("loose"), flags("loose")
          client.succeed(imap("alice", "${login alice}", inbox, f"-X 'UID STORE {uid('shared')} +FLAGS (\\Deleted)'"))
          assert "Deleted" in flags("shared"), flags("shared")
          client.succeed(imap("alice", "${login alice}", inbox, f"-X 'UID MOVE {uid('trouble')} {inbox}.Archive'"))
          assert mails("${login reports}", "mailbox Archive subject trouble") == "1"
          assert mails("${login reports}", "mailbox INBOX subject trouble") == "0"
          client.succeed(imap("alice", "${login alice}", "", f"-X 'CREATE {inbox}.Kept'"))
          mx.succeed("doveadm mailbox list -u ${login reports} | grep -qx Kept")
    '';
}
