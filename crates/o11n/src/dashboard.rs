use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::{IsTerminal, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::Error;
use crate::reach::Told;
use crate::status::{Outcome, State};
use crate::store::Org;
use crate::{ssh, util};

#[derive(Serialize, Deserialize)]
struct Cached {
    state: State,
    why: String,
    at: u64,
}

struct Row {
    key: String,
    state: Option<State>,
    why: String,
    at: u64,
    stale: bool,
    order: usize,
}

impl Row {
    fn running(&self) -> bool {
        self.stale || self.state.is_none()
    }

    fn rank(&self) -> u8 {
        match self.state {
            Some(State::Fail) => 0,
            None => 1,
            Some(State::Skip) => 2,
            Some(State::Ok) => 3,
        }
    }
}

enum Key {
    Quit,
    Down,
    Up,
    PageDown,
    PageUp,
    Top,
    Bottom,
}

const REACH: usize = 10_000;

const AGE: usize = 4;

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs())
}

fn ago(seconds: u64) -> String {
    match seconds {
        0..60 => format!("{seconds}s"),
        60..3600 => format!("{}m", seconds / 60),
        3600..86400 => format!("{}h", seconds / 3600),
        _ => format!("{}d", seconds / 86400),
    }
}

struct Board {
    rows: Vec<Row>,
    top: usize,
}

impl Board {
    fn new(checks: Vec<String>, reaching: &[String], cache: &BTreeMap<String, Cached>) -> Self {
        let row = |key: String, order: usize| match cache.get(&key) {
            Some(cached) => Row {
                key,
                state: Some(cached.state),
                why: cached.why.clone(),
                at: cached.at,
                stale: true,
                order,
            },
            None => Row {
                key,
                state: None,
                why: String::new(),
                at: 0,
                stale: false,
                order,
            },
        };
        let mut rows: Vec<Row> = checks
            .into_iter()
            .enumerate()
            .map(|(order, key)| row(key, order))
            .collect();
        for (index, host) in reaching.iter().enumerate() {
            let base = REACH * (index + 1);
            let prefix = format!("{host} reach ");
            let told: Vec<&String> = cache.keys().filter(|key| key.starts_with(&prefix)).collect();
            if told.is_empty() {
                rows.push(row(format!("{host} reach"), base));
            } else {
                rows.extend(
                    told.into_iter()
                        .enumerate()
                        .map(|(at, key)| row(key.clone(), base + at)),
                );
            }
        }
        Self { rows, top: 0 }
    }

    fn checked(&mut self, order: usize, outcome: Outcome) {
        let (state, why) = outcome.told();
        if let Some(row) = self.rows.iter_mut().find(|row| row.order == order) {
            row.state = Some(state);
            row.why = why;
            row.at = now();
            row.stale = false;
        }
    }

    fn reached(&mut self, index: usize, host: &str, told: Vec<Told>) {
        let prefix = format!("{host} reach");
        self.rows
            .retain(|row| row.key != prefix && !row.key.starts_with(&format!("{prefix} ")));
        let base = REACH * (index + 1);
        self.rows.extend(told.into_iter().enumerate().map(|(at, told)| Row {
            key: told.key,
            state: Some(told.state),
            why: told.why,
            at: now(),
            stale: false,
            order: base + at,
        }));
    }

    fn sorted(&self) -> Vec<&Row> {
        let mut rows: Vec<&Row> = self.rows.iter().collect();
        rows.sort_by_key(|row| (row.rank(), row.order));
        rows
    }

    fn count(&self, state: State) -> usize {
        self.rows
            .iter()
            .filter(|row| !row.stale && row.state == Some(state))
            .count()
    }

    fn done(&self) -> bool {
        !self.rows.iter().any(Row::running)
    }

    fn header(&self) -> String {
        let running = self.rows.iter().filter(|row| row.running()).count();
        let mut header = format!(
            "{} fail  {} skip  {} ok  ",
            self.count(State::Fail),
            self.count(State::Skip),
            self.count(State::Ok)
        );
        if running == 0 {
            header += "· done";
        } else {
            let _ = write!(header, "{running} running");
        }
        if self.rows.iter().any(|row| row.stale) {
            header += " · dim, with its age: the last run's, until this one tells";
        }
        header + " · q quits"
    }

    // Policy: a key longer than its column, at most two fifths of the width, is cut, so that the why has the rest.
    fn lines(&self, width: usize, at: u64) -> Vec<String> {
        let rows = self.sorted();
        let keys = rows
            .iter()
            .map(|row| row.key.chars().count())
            .max()
            .unwrap_or(0)
            .min(width * 2 / 5);
        let indent = 4 + 1 + AGE + 1 + keys + 2;
        let cut = |text: &str, room: usize| -> String { text.chars().take(room).collect() };
        let mut lines = Vec::new();
        for row in rows {
            let (word, color) = match row.state {
                None => ("..", 36),
                Some(State::Fail) => ("fail", 31),
                Some(State::Skip) => ("skip", 33),
                Some(State::Ok) => ("ok", 32),
            };
            let dim = if row.stale { "2;" } else { "" };
            let age = if row.stale {
                ago(at.saturating_sub(row.at))
            } else {
                String::new()
            };
            let key = cut(&row.key, keys);
            let mut said = row.why.lines();
            let why = cut(said.next().unwrap_or_default(), width.saturating_sub(indent));
            lines.push(format!(
                "\x1b[{dim}{color}m{word:<4}\x1b[0;{dim}39m {age:>AGE$} {key:<keys$}  {why}\x1b[0m"
            ));
            if row.state == Some(State::Fail) {
                for more in said {
                    let more = cut(more, width.saturating_sub(indent));
                    lines.push(format!("\x1b[{dim}39m{:indent$}{more}\x1b[0m", ""));
                }
            }
        }
        lines
    }

    fn frame(&mut self, (width, height): (usize, usize)) -> String {
        let lines = self.lines(width, now());
        let room = height.saturating_sub(1).max(1);
        self.top = self.top.min(lines.len().saturating_sub(room));
        let header: String = self.header().chars().take(width).collect();
        let mut frame = format!("\x1b[H\x1b[1m{header}\x1b[0m\x1b[K");
        for line in lines.iter().skip(self.top).take(room) {
            let _ = write!(frame, "\r\n{line}\x1b[K");
        }
        frame + "\x1b[J"
    }

    fn scroll(&mut self, key: &Key, height: usize) {
        let page = height.saturating_sub(2).max(1);
        self.top = match key {
            Key::Down => self.top.saturating_add(1),
            Key::Up => self.top.saturating_sub(1),
            Key::PageDown => self.top.saturating_add(page),
            Key::PageUp => self.top.saturating_sub(page),
            Key::Top => 0,
            Key::Bottom => usize::MAX,
            Key::Quit => self.top,
        };
    }
}

struct Terminal {
    saved: libc::termios,
}

impl Terminal {
    fn enter() -> Result<Self, Error> {
        // SAFETY: termios is plain data that tcgetattr fills.
        let mut saved: libc::termios = unsafe { std::mem::zeroed() };
        // SAFETY: stdin is a terminal and saved a termios.
        if unsafe { libc::tcgetattr(libc::STDIN_FILENO, &raw mut saved) } != 0 {
            return Err(Error::new(format!("tcgetattr: {}", std::io::Error::last_os_error())));
        }
        let mut raw = saved;
        raw.c_lflag &= !(libc::ICANON | libc::ECHO | libc::ISIG);
        raw.c_cc[libc::VMIN] = 1;
        raw.c_cc[libc::VTIME] = 0;
        // SAFETY: as tcgetattr.
        if unsafe { libc::tcsetattr(libc::STDIN_FILENO, libc::TCSANOW, &raw const raw) } != 0 {
            return Err(Error::new(format!("tcsetattr: {}", std::io::Error::last_os_error())));
        }
        let terminal = Self { saved };
        Terminal::write("\x1b[?1049h\x1b[?25l");
        Ok(terminal)
    }

    fn write(text: &str) {
        let mut stdout = std::io::stdout().lock();
        let _ = stdout.write_all(text.as_bytes());
        let _ = stdout.flush();
    }

    fn size() -> (usize, usize) {
        // SAFETY: winsize is plain data that ioctl fills.
        let mut size: libc::winsize = unsafe { std::mem::zeroed() };
        // SAFETY: TIOCGWINSZ fills a winsize.
        if unsafe { libc::ioctl(libc::STDOUT_FILENO, libc::TIOCGWINSZ, &raw mut size) } != 0 || size.ws_col == 0 {
            return (80, 24);
        }
        (usize::from(size.ws_col), usize::from(size.ws_row))
    }
}

impl Drop for Terminal {
    fn drop(&mut self) {
        Self::write("\x1b[?25h\x1b[?1049l");
        // SAFETY: as in enter.
        unsafe { libc::tcsetattr(libc::STDIN_FILENO, libc::TCSANOW, &raw const self.saved) };
    }
}

fn keys(sender: &mpsc::Sender<Key>) {
    let mut bytes = std::io::stdin().lock().bytes().map_while(Result::ok);
    while let Some(byte) = bytes.next() {
        let key = match byte {
            b'q' | 3 | 4 => Key::Quit,
            b'j' | 14 => Key::Down,
            b'k' | 16 => Key::Up,
            b' ' | 6 => Key::PageDown,
            b'b' | 2 => Key::PageUp,
            b'g' => Key::Top,
            b'G' => Key::Bottom,
            0x1b => match (bytes.next(), bytes.next()) {
                (Some(b'[' | b'O'), Some(b'B')) => Key::Down,
                (Some(b'[' | b'O'), Some(b'A')) => Key::Up,
                (Some(b'[' | b'O'), Some(b'H')) => Key::Top,
                (Some(b'[' | b'O'), Some(b'F')) => Key::Bottom,
                (Some(b'['), Some(page @ (b'5' | b'6'))) if bytes.next() == Some(b'~') => {
                    if page == b'5' {
                        Key::PageUp
                    } else {
                        Key::PageDown
                    }
                }
                _ => continue,
            },
            _ => continue,
        };
        if sender.send(key).is_err() {
            return;
        }
    }
}

fn cache_path(root: &Path) -> Option<PathBuf> {
    let variable = |name| {
        std::env::var_os(name)
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
    };
    let dir = variable("XDG_CACHE_HOME").or_else(|| variable("HOME").map(|home| home.join(".cache")))?;
    let digest = Sha256::digest(util::flake(root).ok()?.as_bytes());
    let name = digest[..8].iter().fold(String::new(), |mut name, byte| {
        let _ = write!(name, "{byte:02x}");
        name
    });
    Some(dir.join("o11n").join(format!("dashboard-{name}.json")))
}

fn read_cache(path: Option<&Path>) -> BTreeMap<String, Cached> {
    path.and_then(|path| util::read(path).ok().flatten())
        .and_then(|json| serde_json::from_str(&json).ok())
        .unwrap_or_default()
}

// Policy: the cache keeps each outcome from the last run that had it, and, of a host the reach service answered for,
// only what it told this time.
fn write_cache(path: Option<&Path>, board: &Board, reached: &[String]) -> Result<(), Error> {
    let Some(path) = path else { return Ok(()) };
    let mut cache = read_cache(Some(path));
    cache.retain(|key, _| {
        !reached
            .iter()
            .any(|host| key == &format!("{host} reach") || key.starts_with(&format!("{host} reach ")))
    });
    for row in &board.rows {
        if let (false, Some(state)) = (row.stale, row.state) {
            cache.insert(
                row.key.clone(),
                Cached {
                    state,
                    why: row.why.clone(),
                    at: row.at,
                },
            );
        }
    }
    let json = serde_json::to_string(&cache).map_err(|e| Error::new(format!("{}: {e}", path.display())))?;
    util::write(path, &json, true)
}

// Policy: once quit, what runs is stopped by a SIGTERM to o11n's process group, which o11n ignores, when the group is
// o11n's alone, as a shell's job; otherwise it runs to its end.
fn stop_children() -> bool {
    // SAFETY: getpgrp and getpid can't fail; o11n has no handler of its own for SIGTERM to replace.
    unsafe {
        if libc::getpgrp() != libc::getpid() {
            return false;
        }
        libc::signal(libc::SIGTERM, libc::SIG_IGN);
        libc::kill(0, libc::SIGTERM);
    }
    true
}

impl Org {
    pub fn dashboard(&self, groups: &[String]) -> Result<(), Error> {
        if !std::io::stdout().is_terminal() || !std::io::stdin().is_terminal() {
            return Err(Error::new(
                "o11n dashboard draws on a terminal: o11n status and o11n reach print lines",
            ));
        }
        let ids = self.export.expand(groups.iter().map(String::as_str))?;
        let planned = self.checks(&ids)?;
        let reaching = self.reaching(&ids);
        let path = cache_path(&self.root);
        let mut board = Board::new(
            planned
                .iter()
                .map(|(id, check)| format!("{id} {}", check.name()))
                .collect(),
            &reaching,
            &read_cache(path.as_deref()),
        );
        util::quiet();
        ssh::share()?;
        let acting = if reaching.is_empty() {
            None
        } else {
            Some(self.acting("service-reach"))
        };
        let stop = AtomicBool::new(false);
        let (key_sender, key_receiver) = mpsc::channel();
        std::thread::spawn(move || keys(&key_sender));
        let (check_sender, check_receiver) = mpsc::channel();
        let (reach_sender, reach_receiver) = mpsc::channel();
        let mut reached = Vec::new();
        let mut quit_early = false;
        let terminal = Terminal::enter()?;
        std::thread::scope(|scope| {
            self.spawn_checks(scope, &planned, &stop, &check_sender);
            drop(check_sender);
            for (index, host) in reaching.iter().enumerate() {
                let sender = reach_sender.clone();
                let acting = &acting;
                scope.spawn(move || {
                    let said = match acting {
                        Some(Ok(acting)) => self.probe(host, acting, false),
                        Some(Err(error)) => Err(Error::new(error.to_string())),
                        None => return,
                    };
                    let _ = sender.send((index, said));
                });
            }
            drop(reach_sender);
            let mut shown = String::new();
            loop {
                let size = Terminal::size();
                match key_receiver.recv_timeout(Duration::from_millis(50)) {
                    Ok(Key::Quit) | Err(mpsc::RecvTimeoutError::Disconnected) => break,
                    Ok(key) => board.scroll(&key, size.1),
                    Err(mpsc::RecvTimeoutError::Timeout) => {}
                }
                for (index, outcome) in check_receiver.try_iter() {
                    board.checked(index, outcome);
                }
                for (index, said) in reach_receiver.try_iter() {
                    let host = &reaching[index];
                    board.reached(index, host, self.told(host, said));
                    reached.push(host.clone());
                }
                let frame = board.frame(size);
                if frame != shown {
                    Terminal::write(&frame);
                    shown = frame;
                }
            }
            drop(terminal);
            quit_early = !board.done();
            stop.store(true, Ordering::Relaxed);
            if quit_early && !stop_children() {
                util::log("waits for the checks under way");
            }
        });
        ssh::close();
        let mut fails: Vec<&Row> = board
            .rows
            .iter()
            .filter(|row| !row.stale && row.state == Some(State::Fail))
            .collect();
        fails.sort_by_key(|row| row.order);
        for row in &fails {
            println!("{} fail: {}", row.key, row.why.replace('\n', "\n  "));
        }
        if let Err(error) = write_cache(path.as_deref(), &board, &reached) {
            eprintln!("o11n: {error}");
        }
        let pending = board.rows.iter().filter(|row| row.running()).count();
        match (fails.len(), quit_early) {
            (0, _) => Ok(()),
            (failed, false) => Err(Error::new(format!("{failed} of {} failed", board.rows.len()))),
            (failed, true) => Err(Error::new(format!(
                "{failed} of {} failed, and {pending} hadn't told when it was quit",
                board.rows.len()
            ))),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plain(line: &str) -> String {
        let mut plain = String::new();
        let mut chars = line.chars();
        while let Some(c) = chars.next() {
            if c == '\x1b' {
                chars.by_ref().find(char::is_ascii_alphabetic);
            } else {
                plain.push(c);
            }
        }
        plain
    }

    #[test]
    fn the_board_puts_fails_first_and_the_last_run_where_this_one_has_not_told() {
        let mut cache = BTreeMap::new();
        cache.insert(
            "host-alpha version".to_owned(),
            Cached {
                state: State::Fail,
                why: "runs another tree".to_owned(),
                at: now() - 120,
            },
        );
        cache.insert(
            "host-alpha reach beta wg0".to_owned(),
            Cached {
                state: State::Ok,
                why: "0.8 ms".to_owned(),
                at: now() - 120,
            },
        );
        let mut board = Board::new(
            vec!["host-alpha ssh-key".to_owned(), "host-alpha version".to_owned()],
            &["host-alpha".to_owned(), "host-beta".to_owned()],
            &cache,
        );
        let shown = |board: &Board| {
            board
                .lines(200, now())
                .iter()
                .map(|line| plain(line).trim_end().to_owned())
                .collect::<Vec<_>>()
        };
        assert_eq!(
            shown(&board),
            [
                "fail   2m host-alpha version         runs another tree",
                "..        host-alpha ssh-key",
                "..        host-beta reach",
                "ok     2m host-alpha reach beta wg0  0.8 ms",
            ]
        );
        board.checked(0, Outcome::Fail("no answer\nfrom alpha".to_owned()));
        board.checked(1, Outcome::Ok);
        board.reached(
            0,
            "host-alpha",
            vec![Told {
                key: "host-alpha reach internet ipv4".to_owned(),
                state: State::Ok,
                why: "12.0 ms".to_owned(),
            }],
        );
        assert_eq!(
            shown(&board),
            [
                "fail      host-alpha ssh-key              no answer",
                "                                          from alpha",
                "..        host-beta reach",
                "ok        host-alpha version",
                "ok        host-alpha reach internet ipv4  12.0 ms",
            ]
        );
        assert_eq!(
            plain(&board.lines(40, now())[0]),
            "fail      host-alpha ssh-k  no answer"
        );
        assert!(!board.done());
        assert!(plain(&board.frame((80, 3))).starts_with("1 fail  0 skip  2 ok  1 running · q quits"));
    }
}
