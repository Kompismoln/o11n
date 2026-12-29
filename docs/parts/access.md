# Access

What a host lets in from outside its vpns, and what bans those who try it. A host with the `server` role runs fail2ban
(`nixos/org/fail2ban.nix`): one failure bans for a day, longer each time, unless a jail says otherwise, and the org's
own addresses, `<prefix>::/48` and `<prefix4>.0.0/16`, are spared, as sshd's penalties spare them (`nixos/org/ssh.nix`).
It bans with nftables, in sets of its own table, `inet f2b-table`, as iptables refuses the chain of a jail whose name is
over 24 characters, as a jail named after an app can be. `vmTests.mailboxes` bans an address in each of `mx`'s jails,
one of them named that long, and finds it in the jail's set. A jail that reads the journal opens all of the host's local
journals, as journald keeps the lines of a service that runs as an app in a journal of the app's uid, which fail2ban
would otherwise read only if it was there as the jail started.

A ban lasts longer for an address banned before in any jail (`bantime-increment.overalljails`), and `recidive` bans an
address banned 5 times in a day, by any jails, from every port for a week, as fail2ban's journal shows;
`vmTests.mailboxes` bans one 5 times in `dovecot` and finds it in recidive's set.

Before fail2ban, a server (`roles/server.nix`) drops what comes from the ranges on Spamhaus's DROP lists, which it
fetches as it starts and daily, into an nftables table of its own, `inet o11n-drop` (`nixos/org/drop.nix`). A list it
can't fetch, or that holds nothing, leaves the one from before, in `/var/lib/o11n-drop`. `vmTests.drop` drops a client
by each family, keeps the list when it can't fetch another, and leaves a line out that isn't a prefix.

A jail of a password tried, as a module names it in `o11n.passwordJails` (`nixos/password-jails.nix`), has `<jail>-slow`
beside it, which bans by the same filter, on the same ports, at 10 failures in a week: a password tried from many
addresses, each under its jail's own count, is tried all the same. The mail server's jails, Roundcube's, each
WordPress's, each keycloak's and each mobilizon's logins are; `test_password_jails_slow` checks them on the `mail`
inventory.

## Points and jails

| Port             | Module                         | Login                       | Jail                                                           |
| ---------------- | ------------------------------ | --------------------------- | -------------------------------------------------------------- |
| 22               | `nixos/org/ssh.nix`            | keys alone                  | `sshd`, and sshd's `PerSourcePenalties`                        |
| 2602             | `nixos/org/reverse-tunnel.nix` | a password, while it's open | `reverse-tunnel`: 5 failures, an hour                          |
| 587, 993         | `nixos/apps/mail.nix`          | a principal's mail password | `postfix-sasl`, `dovecot`: 5 failures in an hour, 10 in a week |
<<<<<<< signed
=======
| 25, 587          | `nixos/apps/mail.nix`          | an AUTH, but no login       | `postfix-auth-slow`: 10 in a week, banned from 587 and 993     |
>>>>>>> @stamp
| 25               | `nixos/apps/mail.nix`          | none                        | none: a ban would refuse a sender's mail                       |
| 80, 443          | `nixos/nginx.nix`              | each app's own              | per app, below                                                 |
| a vpn's udp port | `nixos/org/wireguard.nix`      | the peer's key              | none: wireguard answers no one without a key                   |

On 80 and 443:

- `wordpress-<app>` (`nixos/apps/wordpress.nix`): 5 failed logins, POSTs to `wp-login.php` answered with anything but a
  redirect, or POSTs to `xmlrpc.php` in an hour, as nginx logs them; `eval-fail2ban-wordpress` runs nginx with a host's
  log format and checks the filter against what it logs.
- each WordPress denies `xmlrpc.php`, `wp-mail.php`, its `wp-config` PHP, `wp-settings.php` and the PHP in `wp-includes`
  but `wp-tinymce.php`, and refuses `wp-login.php` with a 429 to an address that asks for it more than 6 times a minute,
  after 5 at once, which its jail counts as a failed login; `eval-nginx-wordpress` checks both.
- `roundcube-auth` (`nixos/apps/mail.nix`): 5 failed logins to Roundcube in an hour, as it logs them, which also limits
  failed logins to 3 a minute from an address.
- keycloak locks a user out after failed logins (`bruteForceProtected`), and `keycloak-<app>`
  (`nixos/apps/keycloak.nix`) bans an address after 5 wrong passwords, names that aren't a user's, or tries at a locked
  user in an hour, at a login or a reset of a password, as Keycloak logs them, a missing cookie or an expired code not
  counted. Keycloak reads the client's address from `X-Forwarded-For`, which nginx sets to the client's address alone,
  so that a client can't name another to be banned. `vmTests.keycloak` logs in wrong from `mx`, naming another address,
  and finds `mx` banned.
- Nextcloud throttles failed logins itself.
- `mobilizon-<app>` (`nixos/apps/mobilizon.nix`): 10 names tried in an hour, GETs for a profile, `/@<name>` and what's
  under it, or for a webfinger, that mobilizon answers as not found, as nginx logs them; `eval-fail2ban-mobilizon`
  checks the filter as `eval-fail2ban-wordpress` does.
- `mobilizon-<app>-login` (`nixos/apps/mobilizon.nix`): 5 failed logins in an hour, by an email that isn't a user's or a
  wrong password, as Kompismoln/klimatkalendern's mobilizon logs them, with the address `X-Forwarded-For` gives it, to
  the console, which is `container@<app>`'s journal on the host; upstream's logs none. `vmTests.mobilizon` writes such
  lines there and finds the address banned, and not one in a line that only ends as one.
- a mobilizon refuses a sign-up from an address at a disposable domain, as the disposable-email-domains project lists
  them, pinned in `nixos/apps/mobilizon.nix`, or at one of the app's `registration-denylist`, before its moderation;
  `vmTests.mobilizon` signs up at each and at another domain.
- the django apps and jitsi have no jail.

sshd's filter matches each sshd's `sshd-session`, so the `sshd` jail reads `sshd.service` alone, and the reverse
tunnel's has its own.

## Whom an app answers

An app's `access` says whom its endpoint answers (`org/app.nix`), as `nixos/access.nix` has nginx refuse the others with
a 403, before any of the app's locations, so that none that answers by itself, as with `return`, answers them:

- `public`, by default: everyone.
- `org`: the org's addresses, those fail2ban spares, and loopback.
- `key`: those, and whoever has the app's `access-key`, whose link, `<url>/o11n-access?key=<key>`, puts it in a cookie
  of the endpoint's, `o11n_access`, for a year. The link and the cookie carry the key as base64url, and nginx matches it
  in its case:

  ```sh
  o11n secret show app-<name> access-key | tr '+/' '-_' | tr -d '='
  ```

  With `access-until`, a day, the key lets in through that day, in the host's time: `o11n-access-expire`, each midnight,
  takes it from nginx after. `o11n secret generate app-<name> access-key` and an apply shut out each link and cookie of
  the old key.

The app's `altpoints` only redirect to its endpoint, and stay open, as do the endpoint's redirect from http and ACME's
challenges, in a server of their own.

Each host of the org has the endpoint of an app that isn't `public` in `/etc/hosts`, at the first of its `routes` to a
host the app runs on, so that it asks from its own address on that vpn rather than from a public one, and the app's own
host at loopback (`nixos/org/networking.nix`); so do the containers of a drive, a mobilizon and a photos app there,
whose app calls its own endpoint, as Collabora a drive's. A host o11n doesn't configure, as a phone, has no such names,
and is refused.

`vmTests.access` serves `tests/inventories/mail`'s `notes`, open to the org alone, and `preview`, by its key too, on
`web`: `mx`, at its addresses on wg0, reaches both by the names `/etc/hosts` gives it, and `web` at loopback, and
another host neither, by any path, with a wrong key, the key in another case or an empty cookie; the key's link lets it
into `preview` alone, until `web`'s clock is past its `access-until`.

## On a host's vpns

A vpn that's `trusted` has no firewall (`nixos/org/wireguard.nix`), and wireguard checks only where a packet comes from:
a peer that routes the org's addresses through the host reaches whatever listens there, the principals' own addresses
included, as each host routes `org.loCidr` to its loopback. On one that isn't, a host opens what its peers reach it for,
each module its own:

- `nixos/org/vpn-proxy.nix`: each of `o11n.vpnProxies`, a port on each of the host's addresses on its vpns, which
  `systemd-socket-proxyd` passes on to a server on loopback: nix-serve's (`nixos/services/nix-serve.nix`), and each vLLM
  server's and the report's, unless it's meant for the host alone (`nixos/services/vllm.nix`).
- `nixos/services/archive.nix` and `nixos/org/allotments.nix`: the archive's and each allotment's port on its vpn.
- `nixos/org/wireguard.nix`: DNS on the vpns the host resolves for, and each vpn's `allowedTCPPorts` and
  `allowedUDPPorts`.

## Listeners

What a host's peers have no need of listens on loopback, or not at all:

- MariaDB on `127.0.0.1` (`nixos/mysql.nix`): its clients use its socket.
- coolwsd on loopback, at a port of each drive's (`nixos/apps/drive.nix`), which serves that drive's `url` alone.
- prosody on loopback (`nixos/apps/jitsi.nix`), for jicofo, the videobridge and nginx.
- keycloak's cache is local (`nixos/apps/keycloak.nix`), with no cluster to listen for.
- mobilizon runs without Erlang distribution (`nixos/apps/mobilizon.nix`), so neither epmd nor a node listens; it stops
  on SIGTERM, and `mobilizon_ctl` evaluates its commands rather than calling the node.
- nginx's exporter on `127.0.0.1` (`nixos/nginx.nix`).
- nix-serve, each vLLM server and the vLLM report on loopback, for `o11n.vpnProxies` to pass on.
- a vLLM container talks over loopback alone (`nixos/services/vllm.nix`), so its engine's store, on a port of its own
  choosing and every address, answers no one else.
- a `hypr-devstation`'s MariaDB on `127.0.0.1` (`roles/hypr-devstation.nix`).
- resolved answers neither LLMNR nor mDNS (`nixos/org/networking.nix`).

## Reading the logs

A host with the `logs` service (`nixos/services/logs.nix`) lets the service in with its ssh-key to run the summary
`o11n logs` reads (`docs/parts/o11n.md`), and nothing else: no shell, tty or forwarding. The service reads the journal
as a member of `systemd-journal`, and nginx's logs by an ACL, without root. Each keeps 14 days, fewer if it outgrows its
share of `/var` (`docs/parts/state.md`).

Beside what failed, by kind and source, the summary lists what a failure wouldn't show: the logins that worked, to
dovecot and postfix by user and address, and to a web app as a POST to a login answered with a redirect; the mail
postfix sent on, by status and the recipient's domain; sudo and su; the units that failed; the lines journald dropped;
what a guard refused (`docs/parts/mail.md`, `docs/parts/chat.md`); and fail2ban's jails as it last started, and how long
it was down. A list that's cut says how many it left out, and what the host says to its own mail server is routine.
`vmTests.logs` writes a line of each as its service would, and finds it.

A container's journal goes with it. mobilizon logs its warnings and errors alone, each cut at 2 KiB, to its container's
console too (`nixos/apps/mobilizon.nix`), which the host keeps as `container@<app>`'s, and the summary lists them by
kind; `vmTests.mobilizon` has one fail on a request and checks that its error reaches the host and its routine doesn't,
and one with a long URL and finds its error cut. journald drops a line with a private key in it from either journal
(`LogFilterPatterns`), as mobilizon's notifier logs an activity whole, its actors' keys too; `vmTests.mobilizon` writes
one to the container's console and one as `mobilizon.service`, and finds neither kept.

## Probing reach

A host with the `reach` service (`nixos/services/reach.nix`) lets the service in with its ssh-key to run the probe
`o11n reach` reads (`docs/parts/o11n.md`), with `latency` or `speed` as its argument, and nothing else: no shell, tty or
forwarding. The probe tries the hosts the host's routes name, which `/etc/o11n/reach-targets` lists, not any an operator
asks for, pinging as itself, as NixOS's `net.ipv4.ping_group_range` lets every group, without root. The host runs iperf3
on port 5201, which its firewall opens on its vpns alone, for the probes of the hosts that reach it there.
