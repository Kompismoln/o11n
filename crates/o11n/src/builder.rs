use std::fs::File;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::FileTypeExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use clap::Subcommand;

use crate::Error;
use crate::util::{TempDir, exited, log, run};

// Dependency: nixos/services/nix-remote.nix serves the tunnel under this prefix.
const PREFIX: &str = "nix-daemon";

/// Builds on a host with the nix-remote service, through its endpoint on 443: here evaluates, the host builds and
/// keeps the outputs, and the build logs are shown as they come. A build runs on the host whether or not its
/// connection lasts, and a dropped one is attached to again where its log left off.
#[derive(Subcommand)]
pub enum RemoteCommand {
    /// What the host's store says of itself.
    Info {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        options: Vec<String>,
    },
    /// Builds the installables, with the options that evaluate them after them; the host builds with --keep-going.
    Build {
        #[arg(required = true, trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Builds each check of the flake, `.` unless one is given first, with nix build's options after it.
    Check {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Has the host evaluate and build a stage of the org at its HEAD, with o11n at the revision given: both pushed,
    /// as the host fetches them itself.
    Eval { stage: String, o11n: Option<String> },
}

pub struct Builder {
    server: String,
    token: Option<String>,
}

impl Builder {
    pub fn new(server: &str, token: Option<String>) -> Self {
        Self {
            server: server.to_owned(),
            token,
        }
    }

    // Dependency: nixos/services/nix-remote.nix answers 401 without the bearer, and its gost 404 under the prefix.
    pub fn probe(&self) -> Result<String, Error> {
        let temp = TempDir::new()?;
        let url = format!("https://{}/{PREFIX}/probe", self.name());
        let answer = run(
            self.curl(&temp)?
                .args(["-sS", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "20"])
                .arg(&url),
            None,
        )?;
        Ok(answer.trim().to_owned())
    }

    pub fn store_answers(&self) -> Result<(), Error> {
        let temp = TempDir::new()?;
        let tunnel = Tunnel::start(self, &temp)?;
        run(
            Command::new("nix").args(["store", store_info(), "--store", &tunnel.store()]),
            None,
        )
        .map(|_| ())
    }

    fn from_env() -> Result<Self, Error> {
        let url = std::env::var("O11N_REMOTE_BUILDER")
            .ok()
            .filter(|url| !url.is_empty())
            .ok_or_else(|| Error::new("set O11N_REMOTE_BUILDER to the builder's host"))?;
        let server = host(&url).to_owned();
        let token = std::env::var("O11N_REMOTE_BUILDER_TOKEN")
            .ok()
            .filter(|token| !token.is_empty());
        Ok(Self { server, token })
    }

    fn name(&self) -> &str {
        self.server.split(':').next().unwrap_or(&self.server)
    }

    fn curl(&self, temp: &TempDir) -> Result<Command, Error> {
        let mut curl = Command::new("curl");
        if let Some(token) = &self.token {
            let headers = temp.file("headers", &format!("Authorization: Bearer {token}\n"))?;
            curl.arg("-H").arg(format!("@{}", headers.display()));
        }
        Ok(curl)
    }

    // Accommodating for gost, which logs nothing when the tunnel's requests fail: the endpoint is asked once, the
    // same way, for a path under the prefix that the host's gost doesn't serve, which answers 404.
    fn diagnose(&self) {
        let url = format!("https://{}/{PREFIX}/probe", self.name());
        match self.probe() {
            Ok(answer) if answer == "404" => log(format!("{url} answers as it should, so the tunnel itself failed")),
            Ok(answer) if answer == "401" => log(format!("{url}: the bearer token is missing or wrong")),
            Ok(answer) => log(format!("{url}: {answer}")),
            Err(error) => log(format!("{url}: {error}")),
        }
    }
}

pub fn host(url: &str) -> &str {
    let url = url.split_once("://").map_or(url, |(_, rest)| rest);
    url.split('/').next().unwrap_or(url)
}

fn gost_config(builder: &Builder, socket: &Path) -> String {
    let server = if builder.server.contains(':') {
        builder.server.clone()
    } else {
        format!("{}:443", builder.server)
    };
    let proxy = std::env::var("HTTPS_PROXY")
        .or_else(|_| std::env::var("https_proxy"))
        .ok()
        .filter(|proxy| !proxy.is_empty())
        .map(|proxy| host(&proxy).to_owned());
    let mut config = vec![
        "log:".to_owned(),
        "  level: warn".into(),
        "services:".into(),
        "  - name: nix-daemon".into(),
        format!("    addr: {}", socket.display()),
        "    listener:".into(),
        "      type: unix".into(),
        "    handler:".into(),
        "      type: unix".into(),
        "      chain: builder".into(),
        "chains:".into(),
        "  - name: builder".into(),
        "    hops:".into(),
    ];
    if let Some(proxy) = proxy {
        config.extend([
            "      - name: proxy".to_owned(),
            "        nodes:".into(),
            "          - name: proxy".into(),
            format!("            addr: {proxy}"),
            "            connector:".into(),
            "              type: http".into(),
            "            dialer:".into(),
            "              type: tcp".into(),
        ]);
    }
    config.extend([
        "      - name: builder".to_owned(),
        "        nodes:".into(),
        "          - name: builder".into(),
        format!("            addr: {server}"),
        "            connector:".into(),
        "              type: relay".into(),
        "            dialer:".into(),
        "              type: phts".into(),
        "              tls:".into(),
        "                secure: true".into(),
        format!("                serverName: {}", builder.name()),
        "              metadata:".into(),
        format!("                pushPath: /{PREFIX}/push"),
        format!("                pullPath: /{PREFIX}/pull"),
    ]);
    if let Some(token) = &builder.token {
        config.extend([
            "                header:".to_owned(),
            format!("                  Authorization: 'Bearer {token}'"),
        ]);
    }
    config.join("\n") + "\n"
}

struct Tunnel {
    gost: Child,
    socket: PathBuf,
    log: PathBuf,
}

impl Tunnel {
    // Dependency: where only HTTPS_PROXY resolves names, gost needs o11n's patch (o11n#gost).
    fn start(builder: &Builder, temp: &TempDir) -> Result<Self, Error> {
        let socket = temp.path().join("nix-daemon.sock");
        let log = temp.path().join("gost.log");
        let config = temp.file("gost.yaml", &gost_config(builder, &socket))?;
        let output = File::create(&log).map_err(|e| Error::new(format!("{}: {e}", log.display())))?;
        let errors = output.try_clone().map_err(|e| Error::new(e.to_string()))?;
        let gost = Command::new("gost")
            .arg("-C")
            .arg(&config)
            .env("HOME", temp.path())
            .stdin(Stdio::null())
            .stdout(output)
            .stderr(errors)
            .spawn()
            .map_err(|e| Error::new(format!("gost: {e}")))?;
        let mut tunnel = Self { gost, socket, log };
        let started = Instant::now();
        while !std::fs::metadata(&tunnel.socket).is_ok_and(|metadata| metadata.file_type().is_socket()) {
            if matches!(tunnel.gost.try_wait(), Ok(Some(_))) || started.elapsed() > Duration::from_secs(5) {
                tunnel.show_log();
                return Err(Error::new("gost didn't start"));
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        Ok(tunnel)
    }

    fn store(&self) -> String {
        format!("unix://{}", self.socket.display())
    }

    fn show_log(&self) {
        let said = std::fs::read_to_string(&self.log).unwrap_or_default();
        let lines: Vec<&str> = said.lines().collect();
        for line in &lines[lines.len().saturating_sub(20)..] {
            eprintln!("{line}");
        }
    }

    // Policy: after a connection drops, a store that answers through the tunnel again means the connection failed, not
    // the host.
    fn answers(&self) -> bool {
        let Ok(mut info) = Command::new("nix")
            .args(["store", store_info()])
            .args(["--store", &self.store()])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
        else {
            return false;
        };
        let started = Instant::now();
        while started.elapsed() < Duration::from_secs(60) {
            if let Ok(Some(status)) = info.try_wait() {
                return status.success();
            }
            std::thread::sleep(Duration::from_millis(200));
        }
        let _ = info.kill();
        let _ = info.wait();
        false
    }
}

impl Drop for Tunnel {
    fn drop(&mut self) {
        let _ = self.gost.kill();
        let _ = self.gost.wait();
    }
}

// Accommodating for Lix, forked before `nix store info`, which still calls it ping.
fn store_info() -> &'static str {
    match run(Command::new("nix").arg("--version"), None) {
        Ok(version) if version.contains("Lix") => "ping",
        _ => "info",
    }
}

fn status(command: &mut Command) -> Result<(), Error> {
    let program = command.get_program().to_string_lossy().into_owned();
    exited(command.status().map_err(|e| Error::new(format!("{program}: {e}")))?)
}

// Policy: what applies only to building, and nix eval refuses, is left out of the options installables are evaluated
// with.
fn eval_options(options: &[String]) -> Vec<String> {
    let mut kept = Vec::new();
    let mut options = options.iter();
    while let Some(option) = options.next() {
        match option.as_str() {
            "--dry-run" | "--rebuild" | "--print-out-paths" | "--no-link" | "--stdin" => {}
            "-o" | "--out-link" => {
                options.next();
            }
            _ => kept.push(option.clone()),
        }
    }
    kept
}

fn checks(args: &[String]) -> Result<Vec<String>, Error> {
    let (flake, options) = match args.split_first() {
        Some((flake, options)) if !flake.starts_with('-') => (flake.as_str(), options),
        _ => (".", args),
    };
    let system = run(
        Command::new("nix").args(["eval", "--raw", "--impure", "--expr", "builtins.currentSystem"]),
        None,
    )?;
    let names = run(
        Command::new("nix")
            .args(["eval", "--json"])
            .arg(format!("{flake}#checks.{system}"))
            .args(["--apply", "builtins.attrNames"])
            .args(eval_options(options)),
        None,
    )
    .map_err(|error| Error::new(format!("couldn't list the checks of {flake}: {error}")))?;
    let names: Vec<String> = serde_json::from_str(&names).map_err(|e| Error::new(format!("{flake}'s checks: {e}")))?;
    if names.is_empty() {
        return Err(Error::new(format!("{flake} has no checks for {system}")));
    }
    log(format!("checks: {}", names.join(" ")));
    Ok(names
        .iter()
        .map(|name| format!("{flake}#checks.{system}.{name}"))
        .chain(options.iter().cloned())
        .collect())
}

fn build(builder: &Builder, args: &[String]) -> Result<(), Error> {
    let drvs = run(
        Command::new("nix")
            .args(["path-info", "--derivation"])
            .args(eval_options(args)),
        None,
    )?;
    let drvs: Vec<&str> = drvs.lines().filter(|line| !line.is_empty()).collect();
    if drvs.is_empty() {
        return Err(Error::new("the installables are of no derivation"));
    }
    copy(builder, &drvs)?;
    let names: Vec<&str> = drvs.iter().map(|drv| drv.rsplit('/').next().unwrap_or(drv)).collect();
    follow(builder, &names)
}

fn copy(builder: &Builder, drvs: &[&str]) -> Result<(), Error> {
    let temp = TempDir::new()?;
    let tunnel = Tunnel::start(builder, &temp)?;
    let (copied, disconnected) = watched(
        Command::new("nix")
            .args(["copy", "--derivation", "--to", &tunnel.store()])
            .args(drvs),
    )?;
    if copied.is_err() {
        tunnel.show_log();
        if disconnected && tunnel.answers() {
            log(format!(
                "the connection to {}'s daemon dropped, though it still answers: gost's log above says why",
                builder.name()
            ));
        } else {
            builder.diagnose();
        }
    }
    copied
}

// Dependency: nixos/services/nix-remote-build.py says these between the lines of a build's log.
const SAID: &[u8] = b"nix-remote-build: ";

#[derive(Debug, PartialEq)]
enum Line<'a> {
    Run(u64),
    Running,
    Exit(i32),
    Said(&'a str),
    Log,
}

fn line(line: &[u8]) -> Line<'_> {
    let Some(said) = line.strip_prefix(SAID) else {
        return Line::Log;
    };
    let said = std::str::from_utf8(said).unwrap_or("").trim_end();
    if let Some(run) = said.strip_prefix("run ").and_then(|run| run.parse().ok()) {
        Line::Run(run)
    } else if said == "running" {
        Line::Running
    } else if let Some(code) = said.strip_prefix("exit ").and_then(|code| code.parse().ok()) {
        Line::Exit(code)
    } else {
        Line::Said(said)
    }
}

// Policy: a connection that drops is attached to again, at the run it was of and the byte of its log it had reached,
// for as long as each time another line of the log comes, as the build goes on on the host meanwhile.
const ATTEMPTS: u32 = 10;

fn follow(builder: &Builder, drvs: &[&str]) -> Result<(), Error> {
    let temp = TempDir::new()?;
    let body = temp.file("drvs", &(drvs.join("\n") + "\n"))?;
    let mut attached: Option<u64> = None;
    let mut offset: u64 = 0;
    let mut failed = 0;
    loop {
        let query = attached
            .map(|run| format!("?run={run}&from={offset}"))
            .unwrap_or_default();
        let url = format!("https://{}/nix-build/{query}", builder.name());
        let mut child = builder
            .curl(&temp)?
            .args([
                "-sS",
                "-N",
                "--fail-with-body",
                "-H",
                "Content-Type: text/plain",
                "--data-binary",
            ])
            .arg(format!("@{}", body.display()))
            .arg(&url)
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|e| Error::new(format!("curl: {e}")))?;
        let mut exit = None;
        let mut came = false;
        if let Some(stdout) = child.stdout.take() {
            let mut reader = BufReader::new(stdout);
            let mut said = Vec::new();
            let mut out = std::io::stderr().lock();
            while reader.read_until(b'\n', &mut said).unwrap_or(0) > 0 {
                match line(&said) {
                    Line::Run(run) => attached = attached.or(Some(run)),
                    Line::Running => {}
                    Line::Exit(code) => exit = Some(code),
                    Line::Said(what) => log(what.to_owned()),
                    Line::Log => {
                        let _ = out.write_all(&said);
                        offset += said.len() as u64;
                        came = true;
                    }
                }
                said.clear();
            }
        }
        let status = child.wait().map_err(|e| Error::new(format!("curl: {e}")))?;
        match exit {
            Some(0) => {
                log(format!("built on {}", builder.name()));
                return Ok(());
            }
            Some(code) => return Err(Error::status(code)),
            None if status.code() == Some(22) => {
                return Err(Error::new(format!("{} refused the build", builder.name())));
            }
            None => {}
        }
        failed = if came { 1 } else { failed + 1 };
        if failed > ATTEMPTS {
            builder.diagnose();
            return Err(Error::new(format!(
                "the build's connection to {} dropped {ATTEMPTS} times in a row; it may still be running there",
                builder.name()
            )));
        }
        log(format!(
            "the build's connection to {} dropped; attaching again{}",
            builder.name(),
            attached
                .map(|run| format!(" to run {run} at byte {offset} of its log"))
                .unwrap_or_default()
        ));
        std::thread::sleep(Duration::from_secs(u64::from(2u32.pow(failed.min(6)))));
    }
}

// Fact: what nix says, as Lix does, when the daemon's end of the connection closes.
const DISCONNECTED: &[u8] = b"daemon disconnected unexpectedly";

// Policy: nix's stderr passes through as it comes, so the build logs show as they did, and is read for whether the
// daemon's connection dropped.
fn watched(command: &mut Command) -> Result<(Result<(), Error>, bool), Error> {
    let program = command.get_program().to_string_lossy().into_owned();
    let mut child = command
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| Error::new(format!("{program}: {e}")))?;
    let mut disconnected = false;
    if let Some(stderr) = child.stderr.take() {
        let mut reader = BufReader::new(stderr);
        let mut line = Vec::new();
        let mut out = std::io::stderr().lock();
        while reader
            .read_until(b'\n', &mut line)
            .map_err(|e| Error::new(format!("{program}: {e}")))?
            > 0
        {
            disconnected |= line.windows(DISCONNECTED.len()).any(|window| window == DISCONNECTED);
            let _ = out.write_all(&line);
            line.clear();
        }
    }
    let status = child.wait().map_err(|e| Error::new(format!("{program}: {e}")))?;
    Ok((exited(status), disconnected))
}

fn info(builder: &Builder, options: &[String]) -> Result<(), Error> {
    let temp = TempDir::new()?;
    let tunnel = Tunnel::start(builder, &temp)?;
    let answered = status(
        Command::new("nix")
            .args(["store", store_info(), "--store", &tunnel.store()])
            .args(options),
    );
    if answered.is_err() {
        tunnel.show_log();
        builder.diagnose();
    }
    answered
}

// Dependency: the host answers with nix's output, and a last line with its exit status.
fn eval(builder: &Builder, org: &Path, stage: &str, o11n: Option<&str>) -> Result<(), Error> {
    if let Some(o11n) = o11n
        && !(o11n.len() == 40 && o11n.chars().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()))
    {
        return Err(Error::new(format!("{o11n}: give o11n's revision whole")));
    }
    let git = |args: &[&str]| run(Command::new("git").arg("-C").arg(org).args(args), None);
    let revision = git(&["rev-parse", "HEAD"])?.trim().to_owned();
    if git(&["branch", "-r", "--contains", &revision])?.trim().is_empty() {
        return Err(Error::new(format!("{revision} isn't pushed, and the host fetches it")));
    }

    let temp = TempDir::new()?;
    let url = format!(
        "https://{}/nix-eval/{stage}/{revision}{}",
        builder.name(),
        o11n.map(|o11n| format!("/{o11n}")).unwrap_or_default()
    );
    let mut curl = builder.curl(&temp)?;
    let mut child = curl
        .args(["-sS", "-N", "--fail-with-body"])
        .arg(&url)
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|e| Error::new(format!("curl: {e}")))?;
    let mut exit = None;
    if let Some(stdout) = child.stdout.take() {
        for line in BufReader::new(stdout).lines() {
            let line = line.map_err(|e| Error::new(format!("curl: {e}")))?;
            match line
                .strip_prefix("nix-remote-eval: exit ")
                .and_then(|code| code.parse::<i32>().ok())
            {
                Some(code) => exit = Some(code),
                None => println!("{line}"),
            }
        }
    }
    let _ = child.wait();
    match exit {
        None => Err(Error::new(format!(
            "the evaluation on {} didn't finish",
            builder.name()
        ))),
        Some(0) => {
            log(format!("evaluated and built on {}", builder.name()));
            Ok(())
        }
        Some(code) => Err(Error::status(code)),
    }
}

pub fn remote(org: &Path, command: RemoteCommand) -> Result<(), Error> {
    let builder = Builder::from_env()?;
    match command {
        RemoteCommand::Info { options } => info(&builder, &options),
        RemoteCommand::Build { args } => build(&builder, &args),
        RemoteCommand::Check { args } => build(&builder, &checks(&args)?),
        RemoteCommand::Eval { stage, o11n } => eval(&builder, org, &stage, o11n.as_deref()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shell(script: &str) -> (bool, bool) {
        let (status, disconnected) = watched(Command::new("sh").args(["-c", script])).unwrap();
        (status.is_ok(), disconnected)
    }

    #[test]
    fn line_tells_what_the_builder_says_from_the_log() {
        assert_eq!(line(b"nix-remote-build: run 3\n"), Line::Run(3));
        assert_eq!(line(b"nix-remote-build: running\n"), Line::Running);
        assert_eq!(line(b"nix-remote-build: exit 100\n"), Line::Exit(100));
        assert_eq!(
            line(b"nix-remote-build: the builder restarted, which stopped run 2\n"),
            Line::Said("the builder restarted, which stopped run 2")
        );
        assert_eq!(line(b"vllm> nix-remote-build: run 3\n"), Line::Log);
        assert_eq!(line(b"building '/nix/store/x.drv'...\n"), Line::Log);
    }

    #[test]
    fn watched_tells_a_dropped_daemon_from_a_failed_build() {
        assert_eq!(
            shell("echo 'error: Nix daemon disconnected unexpectedly (maybe it crashed?)' >&2; exit 1"),
            (false, true)
        );
        assert_eq!(
            shell("echo 'error: builder for /nix/store/x.drv failed with exit code 1' >&2; exit 1"),
            (false, false)
        );
        assert_eq!(shell("printf 'no newline at the end' >&2"), (true, false));
    }
}
