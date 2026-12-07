{
  pkgs,
  o11nLib,
  gate,
  location,
  o11n,
  o11n-dev,
}:
let
  inherit (pkgs) lib;
  inherit (import ./lib.nix { inherit pkgs; })
    callTests
    mkCheck
    evalNixosModule
    evalNixosModuleWith
    ;

  args = {
    inherit
      pkgs
      lib
      o11nLib
      evalNixosModule
      evalNixosModuleWith
      ;
  };

  # Policy: a check that runs a host's http context logs where it runs.
  # Accommodating for nixos/access.nix's maps, which include the access-keys o11n-access writes on the host.
  localHttp = ''
    sed -e "s#/var/log/nginx/access.log#$PWD/access.log#" -e "s#/run/o11n-access/#$PWD/access-key-#" "$http" > http.conf
    grep -o "$PWD/access-key-[^;]*" http.conf | xargs -r touch
  '';

  entries = dir: type: lib.attrNames (lib.filterAttrs (_: t: t == type) (builtins.readDir dir));

  nixosChecks = lib.genAttrs' (lib.filter (lib.hasSuffix ".nix") (entries ./nixos "regular")) (
    file:
    let
      name = "eval-nixos-${lib.removeSuffix ".nix" file}";
    in
    lib.nameValuePair name (mkCheck name (callTests ./nixos/${file} args))
  );

  inventories = lib.genAttrs (entries ./inventories "directory") (
    inventory:
    let
      path = ./inventories/${inventory};
    in
    o11nLib.fromInventory {
      inherit path;
      inputs = lib.optionalAttrs (builtins.pathExists (path + "/inputs.nix")) (
        let
          inputs = import (path + "/inputs.nix");
        in
        if lib.isFunction inputs then inputs { inherit pkgs; } else inputs
      );
    }
  );

  inventoryChecks = lib.mapAttrs' (
    inventory: outputs:
    let
      name = "eval-inventory-${inventory}";
    in
    lib.nameValuePair name (
      mkCheck name (callTests ./inventories/${inventory}/tests.nix (args // { inherit outputs; }))
    )
  ) inventories;

  homeChecks.eval-homes = pkgs.runCommand "eval-homes" {
    drvs = lib.concatMap (
      outputs:
      map (home: builtins.unsafeDiscardOutputDependency home.activationPackage.drvPath) (
        lib.attrValues outputs.homeConfigurations
      )
    ) (lib.attrValues inventories);
  } "touch $out";

  # Policy: o11n reads the sample as an org's clone, and its answers are checked against the keys on disk.
  o11nChecks.eval-o11n-sample =
    pkgs.runCommand "eval-o11n-sample"
      {
        nativeBuildInputs = [ o11n ];
        export = builtins.toFile "export.json" (builtins.toJSON inventories.sample.org.export);
        org = ./inventories/sample;
      }
      ''
        export O11N_EXPORT=$export O11N_ORG_ROOT=$org
        [[ $(o11n recipients service-nix-remote | tr '\n' ' ') == "host-gw root-1 service-nix-remote " ]]
        [[ $(o11n entities 'host:remote-builder+server' 'user-*' | tr '\n' ' ') == "host-gw user-admin " ]]
        [[ $(o11n search tunnel) == service-reverse-tunnel ]]
        [[ $(o11n get build-hosts) == gw ]]
        [[ $(o11n status --list host-gw | grep nix-daemon) == "host-gw nix-daemon" ]]
        [[ $(o11n status --list app-mail | grep submission) == "app-mail submission mail.example.com" ]]
        [[ $(o11n status --list host-web | grep nix-daemon) == "host-web nix-daemon" ]]
        [[ -f $org/$(o11n path public-key host-gw ssh-key) && -f $org/$(o11n path sops-file user-admin) ]]
        [[ -f $org/$(o11n path identity user-admin) ]]
        diff <(o11n sops-yaml service-nix-remote) - <<EOF
        creation_rules:
          - path_regex: enc/service-nix-remote.yaml
            key_groups:
              - age:
                - $(cat $org/public-keys/host-gw-age-key.pub)
                - $(cat $org/public-keys/root-1-age-key.pub)
                - $(cat $org/public-keys/service-nix-remote-age-key.pub)
        EOF
        ! o11n entities user-nobody
        touch $out
      '';

  # Policy: a router is checked by what o11n has it run, and what it derives from the hosts behind it.
  o11nChecks.eval-o11n-mesh =
    pkgs.runCommand "eval-o11n-mesh"
      {
        nativeBuildInputs = [ o11n ];
        export = builtins.toFile "export.json" (builtins.toJSON inventories.mesh.org.export);
        org = ./inventories/mesh;
      }
      ''
        export O11N_EXPORT=$export O11N_ORG_ROOT=$org
        diff <(o11n status --list host-windsor | grep -Ev ' (identity|recipients|secrets|public-key .*|secret .*)$') - <<EOF
        org o11n
        host-windsor openwrt
        host-windsor lan alpha
        host-windsor lan beta
        host-windsor glesys alpha.example.com
        host-windsor glesys beta.example.com
        EOF
        touch $out
      '';

  # Policy: the router's script, run twice on a router's own UCI, changes what the org says, keeps the rest, and puts
  # o11n's sections after the router's own, in place of those it named before.
  openwrtChecks.eval-openwrt-mesh =
    pkgs.runCommand "eval-openwrt-mesh"
      {
        nativeBuildInputs = [ pkgs.uci ];
        script = inventories.mesh.org.host.windsor.openwrt.files."/etc/o11n/uci";
      }
      ''
        mkdir -p bin config delta
        printf '#!/bin/sh\nexec %s -c %s -t %s "$@"\n' "$(command -v uci)" "$PWD/config" "$PWD/delta" > bin/uci
        chmod +x bin/uci
        export PATH=$PWD/bin:$PATH
        printf "config system\n\toption hostname 'OpenWrt'\n\toption timezone 'GMT0'\n" > config/system
        printf "config dropbear\n\toption PasswordAuth 'on'\n" > config/dropbear
        printf "config dnsmasq\n\toption domain 'lan'\n\nconfig host 'o11n_gone'\n\toption ip '192.168.1.9'\n" > config/dhcp
        printf "config defaults\n\toption input 'REJECT'\n\nconfig redirect 'o11n_dmz'\n\toption dest_ip '192.168.1.9'\n\nconfig zone\n\toption name 'wan'\n" > config/firewall
        printf "config interface 'lan'\n\toption device 'br-lan'\n\tlist ipaddr '192.168.2.1/24'\n" > config/network
        printf "config wifi-device 'radio0'\n\toption disabled '1'\n\nconfig wifi-iface 'default_radio0'\n\toption ssid 'OpenWrt'\n\toption encryption 'none'\n" > config/wireless
        sed 's/@o11n-secret:wifi-key@/swordfish/' <<<"$script" > apply
        sh apply
        cp -r config once
        sh apply
        diff -r once config
        diff <(uci show dhcp; uci show dropbear; uci show network; uci show system; uci show wireless) - <<'EOF'
        dhcp.@dnsmasq[0]=dnsmasq
        dhcp.@dnsmasq[0].domain='lan'
        dhcp.o11n_alpha=host
        dhcp.o11n_alpha.ip='192.168.1.11'
        dhcp.o11n_alpha.mac='02:00:00:00:00:01'
        dhcp.o11n_alpha.name='alpha'
        dhcp.o11n_beta=host
        dhcp.o11n_beta.ip='192.168.1.12'
        dhcp.o11n_beta.name='beta'
        dropbear.@dropbear[0]=dropbear
        dropbear.@dropbear[0].PasswordAuth='0'
        dropbear.@dropbear[0].Interface='lan'
        dropbear.@dropbear[0].Port='22'
        dropbear.@dropbear[0].RootPasswordAuth='0'
        network.lan=interface
        network.lan.device='br-lan'
        network.lan.ipaddr='192.168.1.1/24'
        system.@system[0]=system
        system.@system[0].hostname='windsor'
        system.@system[0].timezone='GMT0'
        system.@system[0].zonename='UTC'
        wireless.radio0=wifi-device
        wireless.radio0.disabled='0'
        wireless.default_radio0=wifi-iface
        wireless.default_radio0.ssid='windsor'
        wireless.default_radio0.encryption='psk2'
        wireless.default_radio0.key='swordfish'
        EOF
        diff <(uci show firewall | grep -E '^firewall\.[^.]+=') - <<'EOF'
        firewall.@defaults[0]=defaults
        firewall.@zone[0]=zone
        firewall.o11n_alpha_wg0=redirect
        firewall.o11n_alpha_wg0_6=rule
        firewall.o11n_alpha_wg1=redirect
        firewall.o11n_alpha_wg1_6=rule
        firewall.o11n_beta_wg1=redirect
        firewall.o11n_beta_wg1_6=rule
        firewall.o11n_dmz=redirect
        EOF
        grep -qx "$(printf "\tlist ipaddr '192.168.1.1/24'")" config/network
        touch $out
      '';

  # Policy: the router's GleSYS updater writes its WAN address to each A record and the prefix it delegates to its lan
  # with a host's suffix to each AAAA record, but for those that have it already, in whatever form.
  openwrtChecks.eval-openwrt-glesys =
    pkgs.runCommand "eval-openwrt-glesys"
      {
        nativeBuildInputs = [ pkgs.ucode ];
        script = inventories.mesh.org.host.windsor.openwrt.files."/etc/o11n/glesys";
      }
      ''
        mkdir bin
        cat > bin/ifstatus <<'EOF'
        #!/bin/sh
        case $1 in
        wan) echo '{ "ipv4-address": [ { "address": "203.0.113.7", "mask": 24 } ] }' ;;
        wan6) echo '{ "ipv6-prefix": [ { "address": "2001:db8:0:9d00::", "mask": 56, "assigned": { "lan": { "address": "2001:db8:0:9d00::", "mask": 60 } } } ] }' ;;
        *) exit 1 ;;
        esac
        EOF
        cat > bin/uclient-fetch <<'EOF'
        #!/bin/sh
        for arg; do case $arg in --post-data=*) data=''${arg#--post-data=} ;; esac; done
        echo "''${arg##*/} $data" >> "$PWD/calls"
        case $* in
        */listrecords) cat <<'JSON'
        { "response": { "records": [
          { "recordid": 1, "host": "alpha", "type": "A", "data": "198.51.100.1" },
          { "recordid": 2, "host": "alpha", "type": "AAAA", "data": "2001:db8:0:9d00::fba" },
          { "recordid": 3, "host": "beta", "type": "A", "data": "203.0.113.7" },
          { "recordid": 4, "host": "beta", "type": "AAAA", "data": "2001:0db8:0000:9d00:0000:0000:0000:000b" },
          { "recordid": 5, "host": "gamma", "type": "AAAA", "data": "2001:db8::1" }
        ] } }
        JSON
        ;;
        esac
        EOF
        printf '#!/bin/sh\nshift 2\necho "$*" >> "$PWD/log"\n' > bin/logger
        chmod +x bin/*
        export PATH=$PWD/bin:$PATH
        sh -c "$script"
        diff calls - <<'EOF'
        listrecords domainname=example.com
        updaterecord recordid=1&data=203.0.113.7
        updaterecord recordid=2&data=2001:db8:0:9d00::a
        EOF
        diff log - <<'EOF'
        alpha.example.com A is 203.0.113.7, was 198.51.100.1
        alpha.example.com AAAA is 2001:db8:0:9d00::a, was 2001:db8:0:9d00::fba
        EOF
        touch $out
      '';

  # Policy: a WordPress jail's filter is checked against what nginx logs, run with the host's own log format: a failed
  # login, one answered under load or refused by the rate limit, a POST to xmlrpc.php, however many its slashes, and a
  # login at an altpoint are matched, a login, a GET and another app's requests aren't.
  fail2banChecks.eval-fail2ban-wordpress =
    let
      inherit
        (inventories.mail.nixosConfigurations.web.extendModules {
          modules = [ { services.fail2ban.enable = true; } ];
        })
        config
        ;
    in
    pkgs.runCommand "eval-fail2ban-wordpress"
      {
        nativeBuildInputs = [
          pkgs.curl
          pkgs.fail2ban
          pkgs.nginx
        ];
        filter = config.environment.etc."fail2ban/filter.d/wordpress-blog.conf".source;
        http = builtins.toFile "http.conf" config.services.nginx.commonHttpConfig;
      }
      ''
        ${localHttp}
        cat > nginx.conf <<EOF
        pid $PWD/nginx.pid;
        error_log $PWD/error.log;
        events {}
        http {
          include $PWD/http.conf;
          client_body_temp_path $PWD;
          server {
            listen 127.0.0.1:8080;
            location = /wp-login.php {
              if (\$arg_ok) { return 302 /; }
              if (\$arg_busy) { return 503; }
              if (\$arg_limited) { return 429; }
              return 200;
            }
            location = /xmlrpc.php { return 405; }
          }
        }
        EOF
        nginx -p "$PWD" -e "$PWD/error.log" -c "$PWD/nginx.conf"
        request() { curl -s -o /dev/null -H "Host: $1" "''${@:3}" "http://127.0.0.1:8080$2"; }
        request www.example.org /wp-login.php -d log=alice
        request www.example.org '/wp-login.php?ok=1' -d log=alice
        request www.example.org '/wp-login.php?busy=1' -d log=alice
        request www.example.org '/wp-login.php?limited=1' -d log=alice
        request www.example.org //xmlrpc.php -d '<methodCall/>'
        request www.example.org /wp-login.php
        request example.org /wp-login.php -d log=alice
        request example.net /wp-login.php -d log=alice
        kill "$(cat nginx.pid)"
        fail2ban-regex access.log "$filter" | grep -x 'Lines: 8 lines, 0 ignored, 5 matched, 3 missed'
        touch $out
      '';

  # Policy: the portal lists the apps it names, in its order, described in each language, under the content's heading
  # if it gives one, and the start page's text after them, leaves out of the header a section that asks to be, shows a
  # page without a title as a note, with the commit it names, a section's description, callouts, points, a sandbox and
  # a foundation that links its section's headings, its forms for inquiries and invites as it words them, its CV in
  # its language with its availability by month and its contacts, summaries alone, which its chips and its boxes of
  # experience link to, and links its PDF of all, with the page's address, switches between light and dark, has its
  # header in its accent, and logs in with the client its keycloak keeps.
  portalChecks.eval-portal-mail =
    let
      inherit (inventories.mail.nixosConfigurations.web) config;
    in
    pkgs.runCommand "eval-portal-mail"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.poppler-utils
        ];
        site = config.services.nginx.virtualHosts."www.example.com".root;
        clients = config.systemd.services.keycloak-realms.environment.CLIENTS;
      }
      ''
        listed() { grep -o 'card-\(title\|url\)">[^<]*' "$site/$1" | cut -d'>' -f2 | tr '\n' ' '; }
        [[ $(listed index.html) == "Moln cloud.example.com Möten meet.example.com auth auth.example.com E-post mail.example.com " ]]
        [[ $(listed en/index.html) == "Cloud cloud.example.com meet meet.example.com auth auth.example.com mail mail.example.com " ]]
        grep -qF '<h2>Det vi har</h2>' "$site/index.html" && grep -qF '<h2>Vill du vara med?</h2>' "$site/index.html"
        ! grep -qF '<h2>Services</h2>' "$site/en/index.html" || exit 1
        grep -qF '<section class="wrap" id="services" aria-label="Services">' "$site/en/index.html"
        grep -qF '<h2>Want an account?</h2>' "$site/en/index.html"
        grep -qF '"clientId":"www","issuer":"http://auth.example.com/realms/example"' "$site/index.html"
        grep -qF 'href="http://www.example.com/en/blog/first/"' "$site/en/index.html"
        [[ $(grep -c 'class="note"' "$site/en/index.html") == 2 && $(grep -c 'class="note"' "$site/notes/index.html") == 2 ]]
        grep -qF 'href="https://github.com/Kompismoln/o11n/commit/72f009123e7ea8e47d64f8c2984a5bb2e0365ae2"' "$site/notes/rescue/index.html"
        grep -qF '<code>72f0091</code>' "$site/en/notes/index.html"
        ! grep -qF 'note-commit' "$site/en/notes/hello/index.html" || exit 1
        grep -qF '<title>Test AB</title>' "$site/en/atom.xml"
        grep -qF '<a href="/en/atom.xml">Feed</a>' "$site/en/index.html"
        grep -qF '<a href="http://status.example.com">Driftstatus</a>' "$site/index.html"
        grep -qF '<title>A note without a commit.</title>' "$site/en/atom.xml"
        ! grep -qF '<a href="http://www.example.com/policy/">Villkor</a>' "$site/index.html" || exit 1
        [[ -f $site/policy/index.html ]]
        [[ $(grep -n 'id="services"' "$site/index.html" | cut -d: -f1) -lt $(grep -n '<p>Välkommen.</p>' "$site/index.html" | cut -d: -f1) ]]
        grep -qF '<form class="visitor-form" method="post" action="/invite">' "$site/about/index.html"
        grep -qF '<h2>Vill du ha ett konto?</h2>' "$site/about/index.html"
        ! grep -qF 'action="/invite"' "$site/blog/index.html" || exit 1
        grep -qF '<p>Driftar för föreningar.</p>' "$site/about/index.html"
        grep -qF '<p class="lead">Vi som driftar.</p>' "$site/about/index.html"
        grep -qF '<span class="pill">Tillgänglig från januari</span>' "$site/about/index.html"
        grep -qF '<a href="#skill-wireguard">WireGuard</a>' "$site/about/index.html"
        grep -qF '<li id="skill-wireguard">WireGuard</li>' "$site/about/index.html"
        grep -qF '<li data-month="2026-12">' "$site/about/index.html"
        grep -qF '<span class="value">10%</span>' "$site/about/index.html"
        grep -qF '<p class="eyebrow">Erfarenhet</p>' "$site/about/index.html"
        grep -qF '<p class="eyebrow">Just nu</p>' "$site/about/index.html" && grep -qF '<p>Alice är på semester.</p>' "$site/about/index.html"
        grep -qF '<li class="tone-accent">' "$site/about/index.html"
        grep -qF '<p><strong>Förbli oberoende</strong>Det vi bygger går att sköta utan oss.</p>' "$site/about/index.html"
        grep -qF '<figcaption>Inget når era system ogranskat.</figcaption>' "$site/about/index.html"
        grep -qF '<p class="sandbox-head"><span class="icon icon-shield-check" aria-hidden="true"></span>Granskning</p>' \
          "$site/about/index.html"
        grep -qF '<nav class="foundation" aria-label="Uppdrag">' "$site/about/index.html"
        grep -qF '<form class="visitor-form" method="post" action="/inquiry">' "$site/about/index.html"
        grep -qF '<textarea name="text" rows="5" maxlength="4000">Vi behöver hjälp med …</textarea>' "$site/about/index.html"
        grep -qF '<input type="hidden" name="back" value="/about/">' "$site/about/index.html"
        grep -qF '<p class="notice" data-status="sent" hidden>Tack, vi hör av oss!</p>' "$site/about/index.html"
        grep -qF '<textarea name="note" rows="5" maxlength="4000">Hej! Jag vill gärna vara med.</textarea>' "$site/index.html"
        grep -qF '<textarea name="note" rows="5" maxlength="4000"></textarea>' "$site/en/index.html"
        grep -qF '<a href="mailto:carol@elsewhere.test">carol@elsewhere.test</a>' "$site/about/index.html"
        ! grep -qF 'action="/inquiry"' "$site/en/about/index.html" || exit 1
        grep -qF '<li><a href="#automatisera">' "$site/about/index.html" && grep -qF '<h2 id="automatisera"' "$site/about/index.html"
        grep -qF '<a class="foundation-base" href="#drift">' "$site/about/index.html" && grep -qF '<h2 id="drift"' "$site/about/index.html"
        [[ -f $site/icons/unplug.svg && -f $site/icons/shield-check.svg ]]
        grep -qF 'class="icon-button theme-toggle" aria-label="Light or dark mode"' "$site/en/index.html"
        grep -qF '<header class="site-header on-accent">' "$site/index.html"
        grep -qF 'data-auth="login" aria-label="Logga in"' "$site/index.html"
        grep -qF 'Föreningens <a href="http://www.example.com/policy/">e-post</a>.' "$site/about/index.html"
        [[ $(grep -c '<a href="#skill-wireguard">WireGuard</a>' "$site/about/index.html") == 2 ]]
        grep -qF '<span class="month">jan&nbsp;→</span>' "$site/about/index.html"
        grep -qF '<a href="mailto:alice@example.com">alice@example.com</a>' "$site/about/index.html"
        grep -qF '<span class="icon icon-github" aria-hidden="true"></span><a href="https://github.com/alice">GitHub</a>' \
          "$site/about/index.html"
        grep -qF 'icon-briefcase" aria-hidden="true"></span>Enskild firma med F-skatt</li>' "$site/about/index.html"
        grep -qF 'icon-map-pin" aria-hidden="true"></span>Stockholm</li>' "$site/about/index.html"
        ! grep -qF 'Driftansvarig&nbsp;·' "$site/about/index.html" || exit 1
        [[ -f $site/icons/github.svg ]]
        grep -qF '<span class="cv-period">2020–nu</span>' "$site/about/index.html"
        ! grep -qF 'Satte upp' "$site/about/index.html" || exit 1
        grep -qF 'href="/about/cv.pdf"' "$site/about/index.html" && grep -qF 'href="/about/cv.en.pdf"' "$site/en/about/index.html"
        grep -qF 'Example AB' "$site/en/about/index.html" && ! grep -qF 'Driftar' "$site/en/about/index.html" || exit 1
        pdftotext "$site/about/cv.pdf" - | grep -qF 'Satte upp e-post för föreningen.'
        pdftotext "$site/about/cv.pdf" - | grep -qF 'TEKNISK KOMPETENS'
        pdftotext "$site/about/cv.en.pdf" - | grep -qF '2018–2020'
        pdftotext "$site/about/cv.pdf" - | grep -qF 'alice@example.com'
        pdftotext "$site/about/cv.pdf" - | grep -qF 'Enskild firma med F-skatt'
        pdftotext "$site/about/cv.pdf" - | grep -qF 'Stockholm'
        pdftotext "$site/about/cv.pdf" - | grep -qF '100%'
        pdftotext "$site/about/cv.pdf" - | grep -qF 'www.example.com/about/'
        pdftotext "$site/about/cv.en.pdf" - | grep -qF 'www.example.com/en/about/'
        jq -e '.[] | select(.representation.clientId == "www") | .realm == "example" and .representation.publicClient
          and .representation.redirectUris == ["http://www.example.com/*"]' <<<"$clients"
        touch $out
      '';

  # Policy: a site whose section has a chip that names a skill its CV doesn't have fails to build, and says which.
  portalChecks.eval-portal-chips =
    let
      inherit (inventories.mail) org;
      content = pkgs.runCommand "content" { } ''
        cp -r ${./inventories/mail/site} $out
        chmod -R u+w $out
        echo '{{ <skills items={["Ansible"]} /> }}' >> $out/about/_index.md
      '';
      inherit
        (import ../nixos/apps/portal/site.nix {
          inherit lib org pkgs;
          app = org.app.www // {
            inherit content;
          };
        })
        site
        ;
    in
    pkgs.runCommand "eval-portal-chips" { } ''
      grep -qF "about/index.html: a chip names ansible, a skill the section's CV in its language doesn't have" \
        ${pkgs.testers.testBuildFailure site}/testBuildFailure.log
      touch $out
    '';

  # Policy: a site whose component names an icon the site doesn't have fails to build, and says which.
  portalChecks.eval-portal-icons =
    let
      inherit (inventories.mail) org;
      content = pkgs.runCommand "content" { } ''
        cp -r ${./inventories/mail/site} $out
        chmod -R u+w $out
        echo '{{ <points items={[["rocket", "accent", "Fort", "Snabbt."]]} /> }}' >> $out/about/_index.md
      '';
      inherit
        (import ../nixos/apps/portal/site.nix {
          inherit lib org pkgs;
          app = org.app.www // {
            inherit content;
          };
        })
        site
        ;
    in
    pkgs.runCommand "eval-portal-icons" { } ''
      grep -qF "about/index.html: a component names the icon rocket, which the site doesn't have" \
        ${pkgs.testers.testBuildFailure site}/testBuildFailure.log
      touch $out
    '';

  # Policy: a site whose section has a form for inquiries fails to build when the portal has no address for them.
  portalChecks.eval-portal-inquiry =
    let
      inherit (inventories.mail) org;
      inherit
        (import ../nixos/apps/portal/site.nix {
          inherit lib org pkgs;
          app = org.app.www // {
            inquiries = null;
          };
        })
        site
        ;
    in
    pkgs.runCommand "eval-portal-inquiry" { } ''
      grep -qF "the section /about/ has extra.inquiry, a form that mails the portal's inquiries, which it has no address for" \
        ${pkgs.testers.testBuildFailure site}/testBuildFailure.log
      touch $out
    '';

  # Policy: a site whose section has a form for an invite fails to build when the portal has no address for them.
  portalChecks.eval-portal-invite =
    let
      inherit (inventories.mail) org;
      inherit
        (import ../nixos/apps/portal/site.nix {
          inherit lib org pkgs;
          app = org.app.www // {
            invites = null;
          };
        })
        site
        ;
    in
    pkgs.runCommand "eval-portal-invite" { } ''
      grep -qF "has extra.invite, a form that mails the portal's requests for an invite, which it has no address for" \
        ${pkgs.testers.testBuildFailure site}/testBuildFailure.log
      touch $out
    '';

  # Policy: a section whose extra.inquiry is the text its form begins with, as it once was, fails the site's build, and
  # says where the text goes.
  portalChecks.eval-portal-inquiry-text =
    let
      inherit (inventories.mail) org;
      content = pkgs.runCommand "content" { } ''
        cp -r ${./inventories/mail/site} $out
        chmod -R u+w $out
        sed -i 's/^\[extra.inquiry\]$/[extra]/; s/^message = """$/inquiry = """/; /^sent = /d' $out/about/_index.md
      '';
      inherit
        (import ../nixos/apps/portal/site.nix {
          inherit lib org pkgs;
          app = org.app.www // {
            inherit content;
          };
        })
        site
        ;
    in
    pkgs.runCommand "eval-portal-inquiry-text" { } ''
      grep -qF "the section /about/ has extra.inquiry as text, which its form begins with: put it under [extra.inquiry] as message" \
        ${pkgs.testers.testBuildFailure site}/testBuildFailure.log
      touch $out
    '';

  # Policy: `o11n site` serves a portal's content where it is, as it is and again as it changes, with each CV's PDF, and
  # leaves nothing behind once it's stopped.
  portalChecks.eval-portal-serve =
    let
      portal = inventories.mail.portals.x86_64-linux.www;
    in
    pkgs.runCommand "eval-portal-serve" { nativeBuildInputs = [ pkgs.curl ]; } ''
      cp -r ${./inventories/mail + "/${portal.content}"} content
      chmod -R u+w content
      export TMPDIR=$PWD/tmp
      mkdir tmp
      ${portal.serve} content --port 8111 &
      serves() { for _ in $(seq 100); do [[ $(curl -sf "http://127.0.0.1:8111$1") == *"$2"* ]] && return; sleep 0.2; done; return 1; }
      serves /about/ 'Driftar för föreningar.'
      serves /about/cv.pdf '%PDF'
      sed -i 's/Driftar för föreningar/Driftar för klubbar/' content/about/cv.toml
      serves /about/ 'Driftar för klubbar.'
      sed -i 's/Alice hjälper till/Alice hjälper gärna till/' content/about/_index.md
      serves /about/ 'Alice hjälper gärna till.'
      kill -TERM %1
      wait %1 || true
      [[ -z $(ls tmp) ]]
      touch $out
    '';

  # Policy: the mail server adds an MX where none is its own and an SPF record where there's none, makes its DKIM key and
  # DMARC record what they are to be, and authorizes each other domain's reports in the reports' zone, against a GleSYS
  # that curl's stub plays.
  portalChecks.eval-mail-glesys =
    let
      inherit (inventories.mail.nixosConfigurations.mx) config;
      unit = config.systemd.services.mail-glesys;
      record = recordid: host: type: data: {
        inherit
          recordid
          host
          type
          data
          ;
      };
      zone = records: builtins.toJSON { response.records = records; };
    in
    pkgs.runCommand "eval-mail-glesys"
      {
        nativeBuildInputs = [ pkgs.jq ];
        inherit (unit.environment) GLESYS_ACCOUNT GLESYS_ZONES;
        comZone = zone [
          (record 1 "example.com" "TXT" "v=spf1 include:_spf.example.net -all")
          (record 2 "_dmarc" "TXT" "v=DMARC1; p=none;")
          (record 3 "s1._domainkey" "TXT" ''"v=DKIM1; k=rsa; " "p=STALE"'')
          (record 4 "example.org._report._dmarc" "TXT" "v=DMARC1")
          (record 5 "@" "MX" "20 mx.other.test.")
        ];
        orgZone = zone [
          (record 10 "@" "MX" "10 mx.websupport.test.")
          (record 11 "_dmarc" "TXT" "v=DMARC1; p=quarantine; rua=mailto:dmarc-reports@example.com")
        ];
      }
      ''
        mkdir bin zones dkim
        printf '%s' "$comZone" > zones/example.com.json
        printf '%s' "$orgZone" > zones/example.org.json
        for domain in example.com example.org; do
          printf 's1._domainkey IN TXT ( "v=DKIM1; k=rsa; "\n\t"p=KEY-%s" ) ;\n' $domain > dkim/$domain.s1.txt
        done
        cat > bin/curl <<'EOF'
        #!${pkgs.bash}/bin/bash
        method=''${*: -1}
        method=''${method##*/}
        fields=() config=
        while (($#)); do
          case $1 in
          --data-urlencode) fields+=("$2"); shift ;;
          -K) config=$2; shift ;;
          esac
          shift
        done
        grep -q '^user = "CL12345:' "$config" || exit 22
        if [[ $method == listrecords ]]; then
          cat "$ZONES/''${fields[0]#domainname=}.json"
        else
          echo "$method ''${fields[*]}" >> "$CALLS"
          echo '{"response":{"status":{"code":200}}}'
        fi
        EOF
        chmod +x bin/curl
        echo key > key
        PATH=$PWD/bin:$PATH ZONES=$PWD/zones CALLS=$PWD/calls GLESYS_KEY=$PWD/key GLESYS_API=https://glesys.test \
          DKIM_DIR=$PWD/dkim bash ${../nixos/apps/mail/glesys.sh} > said
        diff calls - <<'EOF'
        addrecord domainname=example.com host=@ type=MX data=10 mail.example.com. ttl=3600
        updaterecord recordid=3 data=v=DKIM1; k=rsa; p=KEY-example.com
        updaterecord recordid=2 data=v=DMARC1; p=quarantine; rua=mailto:dmarc-reports@example.com
        addrecord domainname=example.com host=example.net._report._dmarc type=TXT data=v=DMARC1 ttl=3600
        addrecord domainname=example.org host=@ type=TXT data=v=spf1 a:mail.example.com -all ttl=3600
        addrecord domainname=example.org host=s1._domainkey type=TXT data=v=DKIM1; k=rsa; p=KEY-example.org ttl=3600
        EOF
        grep -qxF '_dmarc.example.com TXT: v=DMARC1; p=quarantine; rua=mailto:dmarc-reports@example.com, was v=DMARC1; p=none;' said
        rm zones/example.org.json
        ! PATH=$PWD/bin:$PATH ZONES=$PWD/zones CALLS=$PWD/calls GLESYS_KEY=$PWD/key GLESYS_API=https://glesys.test \
          DKIM_DIR=$PWD/dkim bash ${../nixos/apps/mail/glesys.sh} 2> failed || exit 1
        grep -q '^example.org: listing its records failed' failed
        touch $out
      '';

  # Policy: a WordPress site's server, as the host's nginx runs it, passes WordPress's entry points to PHP, which isn't
  # there to answer (502), denies PHP it only includes, PHP in uploads and dotfiles (403), and refuses wp-login.php to an
  # address that asks for it more than 6 times at once (429), wherever its slashes, but nothing else.
  nginxChecks.eval-nginx-wordpress =
    let
      inherit (inventories.mail.nixosConfigurations.web) config;
    in
    pkgs.runCommand "eval-nginx-wordpress"
      {
        nativeBuildInputs = [
          pkgs.curl
          pkgs.nginx
        ];
        execStart = config.systemd.services.nginx.serviceConfig.ExecStart;
      }
      ''
        conf=$(grep -o "/nix/store/[^']*-nginx.conf" <<<"$execStart")
        awk '
          /^ *limit_req_zone / && !inside { print }
          /^    server \{$/ { block = ""; inside = 1 }
          inside { block = block $0 "\n" }
          inside && /^    }$/ { if (block ~ /server_name www\.example\.org;/) printf "%s", block; inside = 0 }
        ' "$conf" |
          sed -E "/^ *listen /d; s#^( *)server \{#\1server {\n\1    listen 127.0.0.1:8080;#; s#^( *)root [^;]*;#\1root $PWD/root;#" > server.conf
        grep -q 'fastcgi_pass' server.conf
        cat > nginx.conf <<EOF
        pid $PWD/nginx.pid;
        error_log $PWD/error.log;
        events {}
        http {
          access_log off;
          client_body_temp_path $PWD;
          include $PWD/server.conf;
        }
        EOF
        for file in index.php wp-login.php wp-admin/admin-ajax.php wp-includes/js/tinymce/wp-tinymce.php \
          wp-content/plugins/plugin/plugin.php wp-config.php wp-config-override.php wp-config-sample.php \
          wp-admin/includes/admin.php wp-includes/version.php \
          wp-includes/theme-compat/header.php wp-content/themes/theme/functions.php wp-content/uploads/shell.php \
          wp-content/uploads/2026/shell.PHP .shell.php wp-settings.php wp-includes/blocks/search.php wp-mail.php; do
          mkdir -p "root/$(dirname "$file")"
          touch "root/$file"
        done
        nginx -p "$PWD" -e "$PWD/error.log" -c "$PWD/nginx.conf"
        status() { curl -s -o /dev/null -w '%{http_code}' -H 'Host: www.example.org' "http://127.0.0.1:8080$1"; }
        expect() {
          local want=$1 path
          shift
          for path; do
            got=$(status "$path")
            [ "$got" = "$want" ] || { echo "$path: $got, not $want"; failed=1; }
          done
        }
        failed=
        expect 502 / /index.php /wp-login.php /wp-admin/admin-ajax.php /wp-includes/js/tinymce/wp-tinymce.php \
          /wp-content/plugins/plugin/plugin.php
        expect 403 /wp-config.php /wp-config-override.php /wp-config-sample.php /wp-admin/includes/admin.php \
          /wp-includes/version.php \
          /wp-includes/theme-compat/header.php /wp-content/themes/theme/functions.php /wp-content/uploads/shell.php \
          /wp-content/uploads/2026/shell.PHP /.shell.php /xmlrpc.php /wp-settings.php /wp-includes/blocks/search.php \
          /wp-mail.php
        login() { curl -s -o /dev/null -w '%{http_code} ' -H 'Host: www.example.org' -d log=alice "http://127.0.0.1:8080$1"; }
        logins=$(for path in /wp-login.php /wp-login.php /wp-login.php /wp-login.php /wp-login.php //wp-login.php \
          '/wp-login.php?action=lostpassword'; do login "$path"; done)
        [ "$logins" = "502 502 502 502 502 429 429 " ] || { echo "logins: $logins"; failed=1; }
        expect 502 /wp-admin/admin-ajax.php /wp-admin/admin-ajax.php /wp-admin/admin-ajax.php /wp-admin/admin-ajax.php \
          /wp-admin/admin-ajax.php /wp-admin/admin-ajax.php /wp-admin/admin-ajax.php
        kill "$(cat nginx.pid)"
        [ -z "$failed" ]
        touch $out
      '';

  # Policy: a mobilizon jail's filter is checked against what nginx logs, run with the host's own log format: a profile
  # or a webfinger not found is matched, one found, a POST, another 404 and another app's requests aren't.
  fail2banChecks.eval-fail2ban-mobilizon =
    let
      inherit
        (inventories.mail.nixosConfigurations.web.extendModules {
          modules = [ { services.fail2ban.enable = true; } ];
        })
        config
        ;
    in
    pkgs.runCommand "eval-fail2ban-mobilizon"
      {
        nativeBuildInputs = [
          pkgs.curl
          pkgs.fail2ban
          pkgs.nginx
        ];
        filter = config.environment.etc."fail2ban/filter.d/mobilizon-calendar.conf".source;
        http = builtins.toFile "http.conf" config.services.nginx.commonHttpConfig;
      }
      ''
        ${localHttp}
        cat > nginx.conf <<EOF
        pid $PWD/nginx.pid;
        error_log $PWD/error.log;
        events {}
        http {
          include $PWD/http.conf;
          client_body_temp_path $PWD;
          server {
            listen 127.0.0.1:8080;
            location = /@alice { return 200; }
            location / { return 404; }
          }
        }
        EOF
        nginx -p "$PWD" -e "$PWD/error.log" -c "$PWD/nginx.conf"
        request() { curl -s -o /dev/null -H "Host: $1" "''${@:3}" "http://127.0.0.1:8080$2"; }
        request example.net /@bob
        request example.net /@carol/events -I
        request example.net '/.well-known/webfinger?resource=acct:dave@example.net'
        request example.net /@alice
        request example.net /@bob/inbox -d '{}'
        request example.net /events/nobody
        request www.example.org /@bob
        kill "$(cat nginx.pid)"
        fail2ban-regex access.log "$filter" | grep -x 'Lines: 7 lines, 0 ignored, 3 matched, 4 missed'
        touch $out
      '';

  # Policy: every host of every inventory instantiates, a job each, so that nix-eval-jobs spreads them over its workers.
  hostChecks = lib.concatMapAttrs (
    inventory: outputs:
    lib.mapAttrs' (
      host: nixos:
      let
        name = "eval-system-${inventory}-${host}";
      in
      lib.nameValuePair name (
        pkgs.runCommand name {
          drv = builtins.unsafeDiscardOutputDependency nixos.config.system.build.toplevel.drvPath;
        } "touch $out"
      )
    ) outputs.nixosConfigurations
  ) inventories;

  # Policy: a stick goes where it's needed and can be lost there, so nothing of the inventory's
  # may be on it but the public keys it reads.
  rescueUsb = evalNixosModule [
    ../nixos/org/rescue-usb.nix
    {
      _module.args.org = inventories.sample.org;
      o11n.rescue-usb.via = "gw";
    }
  ];

  systemChecks = hostChecks // {
    eval-rescue-usb-leaks =
      pkgs.runCommand "eval-rescue-usb-leaks"
        {
          drv = builtins.unsafeDiscardOutputDependency rescueUsb.system.build.images.iso-installer.drvPath;
        }
        ''
          bash ${./leaks.sh} ${builtins.storeDir} "$drv" AGE-SECRET-KEY 'ENC\[AES256_GCM' > $out
        '';
  };
in
{
  eval =
    nixosChecks
    // inventoryChecks
    // homeChecks
    // o11nChecks
    // openwrtChecks
    // fail2banChecks
    // nginxChecks
    // portalChecks
    // systemChecks
    // {
      # Fact: their builds run their tests and clippy.
      build-gate = gate;
      build-location = location;
    };
}
// lib.mapAttrs (name: check: if lib.isDerivation check then { ${name} = check; } else check) (
  import ./source.nix {
    inherit pkgs o11n o11n-dev;
    testExport = builtins.toFile "org-export.json" (
      builtins.toJSON (o11nLib.fromInventory { path = ../crates/o11n/test; }).org.export
    );
  }
)
