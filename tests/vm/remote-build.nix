{
  pkgs,
  o11nInputs,
  outputs,
}:
let
  inherit (pkgs) lib;

  inherit (outputs) org;
  inherit (org.host.gw) endpoint;

  certificate = pkgs.runCommand "certificate" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
      -subj /CN=${endpoint} -addext subjectAltName=DNS:${endpoint} \
      -keyout $out/key.pem -out $out/cert.pem
  '';

  # Policy: a build that says a line every half second, and fails when asked to, from what the VM has in its store.
  slow = pkgs.writeText "slow.nix" ''
    { tag, lines ? "20", fail ? "" }:
    let
      bash = builtins.storePath "${pkgs.bash}";
      coreutils = builtins.storePath "${pkgs.coreutils}";
    in
    derivation {
      name = "slow-''${tag}";
      system = "${pkgs.stdenv.hostPlatform.system}";
      builder = "''${bash}/bin/bash";
      args = [ "-c" '''
        for i in $(''${coreutils}/bin/seq 1 ''${lines}); do
          echo "''${tag} line $i"
          ''${coreutils}/bin/sleep 0.5
        done
        ''${if fail != "" then "exit 3" else "echo done > $out"}
      ''' ];
    }
  '';
in
pkgs.testers.runNixOSTest {
  name = "o11n-remote-build";

  imports = [ ./timeout.nix ];
  globalTimeout = 300;

  node.specialArgs = { inherit org o11nInputs; };

  nodes.gw = {
    imports = [
      o11nInputs.sops-nix.nixosModules.sops
      ../../nixos/preserve.nix
      ../../nixos/services/nix-remote.nix
    ];
    _module.args.host = org.host.gw;

    # Duplication: as tests/vm/remote-eval.nix installs the sample's root identity, and routes and makes nix-remote.
    system.activationScripts = {
      sample-age-key = lib.stringAfter [ "specialfs" ] ''
        install -m 400 ${outputs.context.path}/keys/root-1 /run/sample-age-key
      '';
      setupSecrets.deps = [ "sample-age-key" ];
    };
    sops.age = {
      keyFile = "/run/sample-age-key";
      sshKeyPaths = [ ];
    };
    boot.kernel.sysctl."net.ipv6.ip_nonlocal_bind" = 1;
    networking.localCommands = "ip -6 route replace local ${org.loCidr} dev lo";
    users.users.nix-remote = {
      isSystemUser = true;
      group = "nix-remote";
      inherit (org.service.nix-remote.principal) uid;
    };
    users.groups.nix-remote = { };

    services.nginx.virtualHosts.${endpoint} = {
      enableACME = lib.mkForce false;
      sslCertificate = "${certificate}/cert.pem";
      sslCertificateKey = "${certificate}/key.pem";
    };
    security.pki.certificateFiles = [ "${certificate}/cert.pem" ];
    networking.hosts."127.0.0.1" = [ endpoint ];

    nix.package = pkgs.lix;
    nix.settings = {
      substituters = lib.mkForce [ ];
      experimental-features = [ "nix-command" ];
    };
    systemd.services."nix-remote-build@".environment.HEARTBEAT = lib.mkForce "1";

    environment.systemPackages = [ (pkgs.callPackage ../../packages/o11n.nix { }) ];
    system.extraDependencies = [
      pkgs.bash
      pkgs.coreutils
      slow
    ];
    virtualisation.memorySize = 2048;
    virtualisation.cores = 2;
  };

  testScript = ''
    client = "O11N_REMOTE_BUILDER=https://${endpoint} O11N_REMOTE_BUILDER_TOKEN=$(cat /run/secrets/nix-remote/secret-key) o11n remote build -f ${slow}"

    def started(name, args):
        gw.succeed(f"systemd-run --unit={name} --setenv=PATH=$PATH sh -c '{client} {args} >/tmp/{name}.log 2>&1; echo $? >/tmp/{name}.rc'")

    def ended(name):
        gw.wait_until_succeeds(f"test -f /tmp/{name}.rc", timeout=120)
        return gw.succeed(f"cat /tmp/{name}.rc").strip(), gw.succeed(f"cat /tmp/{name}.log")

    def reached(name, line):
        try:
            gw.wait_until_succeeds(f"grep -q '{line}' /tmp/{name}.log", timeout=120)
        finally:
            print(gw.execute(f"cat /tmp/{name}.log; journalctl -u nix-remote-builds --no-pager | tail -20")[1])

    gw.wait_for_unit("nginx.service")
    gw.wait_for_unit("nix-remote-builds.service")
    gw.wait_for_unit("nix-remote-build.socket")

    with subtest("only a request with the bearer gets through"):
        assert gw.succeed("curl -s -o /dev/null -w '%{http_code}' -X POST https://${endpoint}/nix-build/") == "401"

    with subtest("a build whose connection drops is attached to again, and its log comes whole"):
        started("one", "--argstr tag one")
        reached("one", "one line 3")
        gw.succeed("kill $(pgrep -f '[c]url .*nix-build')")
        rc, said = ended("one")
        print(said)
        assert rc == "0", rc
        assert "attaching again to run 1" in said, said
        for i in range(1, 21):
            assert said.count(f"one line {i}\n") == 1, (i, said)

    with subtest("a build outlasts its client, and asked for again it is attached to"):
        started("two", "--argstr tag two")
        reached("two", "two line 2")
        gw.succeed("systemctl stop two")
        gw.succeed("pgrep -f '[s]low-two'")
        said = gw.succeed(f"{client} --argstr tag two 2>&1")
        assert said.count("two line 1\n") == 1 and "two line 20\n" in said, said
        assert gw.succeed("cat /var/lib/nix-remote-builds/*/run | sort -n | tail -1").strip() == "1"

    with subtest("a build that fails fails the client with nix's error"):
        said = gw.fail(f"{client} --argstr tag three --argstr lines 2 --argstr fail yes 2>&1")
        assert "exit code 3" in said, said

    with subtest("a build the builder restarts under fails, and says so"):
        started("four", "--argstr tag four")
        reached("four", "four line 2")
        gw.succeed("systemctl restart nix-remote-builds")
        rc, said = ended("four")
        assert rc != "0", said
        assert "the builder restarted" in said, said
  '';
}
