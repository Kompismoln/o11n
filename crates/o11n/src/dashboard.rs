use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::{IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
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

#[derive(Clone, Copy, PartialEq, Eq)]
enum Origin {
    Check(usize),
    Reach(usize),
}

struct Row {
    key: String,
    state: Option<State>,
    why: String,
    at: u64,
    stale: bool,
    order: usize,
    origin: Origin,
    awaiting: u64,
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
    Char(char),
    Enter,
    Escape,
    Backspace,
    Interrupt,
    Down,
    Up,
    PageDown,
    PageUp,
    Top,
    Bottom,
}

enum Action {
    Stay,
    Quit,
    Rerun,
    RerunAll,
}

enum Find {
    First,
    Next,
    Previous,
}

fn matches(row: &Row, pattern: &str) -> bool {
    let has = |text: &str| {
        if pattern.chars().any(char::is_uppercase) {
            text.contains(pattern)
        } else {
            text.to_lowercase().contains(&pattern.to_lowercase())
        }
    };
    has(&row.key) || has(&row.why)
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

fn cut(text: &str, room: usize) -> String {
    text.chars().take(room).collect()
}

// Policy: the cursor stays on the row it was moved to, found or rerun, wherever its outcome sorts it, or else where it
// was.
struct Board {
    rows: Vec<Row>,
    top: usize,
    cursor: usize,
    selected: Option<String>,
    search: Option<String>,
    pattern: Option<String>,
    notice: Option<String>,
}

impl Board {
    fn new(checks: Vec<String>, reaching: &[String], cache: &BTreeMap<String, Cached>) -> Self {
        let row = |key: String, order: usize, origin: Origin| match cache.get(&key) {
            Some(cached) => Row {
                key,
                state: Some(cached.state),
                why: cached.why.clone(),
                at: cached.at,
                stale: true,
                order,
                origin,
                awaiting: 0,
            },
            None => Row {
                key,
                state: None,
                why: String::new(),
                at: 0,
                stale: false,
                order,
                origin,
                awaiting: 0,
            },
        };
        let mut rows: Vec<Row> = checks
            .into_iter()
            .enumerate()
            .map(|(order, key)| row(key, order, Origin::Check(order)))
            .collect();
        for (index, host) in reaching.iter().enumerate() {
            let base = REACH * (index + 1);
            let prefix = format!("{host} reach ");
            let told: Vec<&String> = cache.keys().filter(|key| key.starts_with(&prefix)).collect();
            if told.is_empty() {
                rows.push(row(format!("{host} reach"), base, Origin::Reach(index)));
            } else {
                rows.extend(
                    told.into_iter()
                        .enumerate()
                        .map(|(at, key)| row(key.clone(), base + at, Origin::Reach(index))),
                );
            }
        }
        Self {
            rows,
            top: 0,
            cursor: 0,
            selected: None,
            search: None,
            pattern: None,
            notice: None,
        }
    }

    fn checked(&mut self, ticket: u64, index: usize, outcome: Outcome) {
        let (state, why) = outcome.told();
        if let Some(row) = self
            .rows
            .iter_mut()
            .find(|row| row.origin == Origin::Check(index) && row.awaiting == ticket)
        {
            row.state = Some(state);
            row.why = why;
            row.at = now();
            row.stale = false;
        }
    }

    fn reached(&mut self, ticket: u64, index: usize, told: Vec<Told>) -> bool {
        let origin = Origin::Reach(index);
        if !self
            .rows
            .iter()
            .any(|row| row.origin == origin && row.awaiting == ticket)
        {
            return false;
        }
        self.rows.retain(|row| row.origin != origin);
        let base = REACH * (index + 1);
        self.rows.extend(told.into_iter().enumerate().map(|(at, told)| Row {
            key: told.key,
            state: Some(told.state),
            why: told.why,
            at: now(),
            stale: false,
            order: base + at,
            origin,
            awaiting: ticket,
        }));
        true
    }

    // Policy: a row that runs again shows what it last told, dimmed and with its age, until it tells again.
    fn rerun(&mut self, ticket: u64, origin: Option<Origin>) {
        for row in &mut self.rows {
            if origin.is_none_or(|origin| row.origin == origin) {
                row.awaiting = ticket;
                row.stale = row.state.is_some();
            }
        }
    }

    fn sorted(&self) -> Vec<&Row> {
        let mut rows: Vec<&Row> = self.rows.iter().collect();
        rows.sort_by_key(|row| (row.rank(), row.order));
        rows
    }

    fn resolve(&mut self) {
        let sorted = self.sorted();
        let found = self
            .selected
            .as_ref()
            .and_then(|selected| sorted.iter().position(|row| &row.key == selected));
        let last = sorted.len().saturating_sub(1);
        self.cursor = found.unwrap_or(self.cursor).min(last);
    }

    fn selection(&mut self) -> Option<Origin> {
        self.resolve();
        self.sorted().get(self.cursor).map(|row| row.origin)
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
        if let Some(text) = &self.search {
            return format!("/{text} · enter finds the first row that has it · esc cancels");
        }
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
            header += " · dim, with its age: what it last told, until it tells again";
        }
        if let Some(notice) = &self.notice {
            let _ = write!(header, " · {notice}");
        }
        header + " · j/k moves · / n N search · enter reruns it · r reruns all · q quits"
    }

    fn lines(&self, width: usize, at: u64) -> Vec<(usize, String)> {
        let rows = self.sorted();
        let keys = rows
            .iter()
            .map(|row| row.key.chars().count())
            .max()
            .unwrap_or(0)
            .min(width * 2 / 5);
        let indent = 4 + 1 + AGE + 1 + keys + 2;
        let mut lines = Vec::new();
        for (position, row) in rows.into_iter().enumerate() {
            let (word, color) = match row.state {
                None => ("..", 36),
                Some(State::Fail) => ("fail", 31),
                Some(State::Skip) => ("skip", 33),
                Some(State::Ok) => ("ok", 32),
            };
            let style = format!(
                "{}{}",
                if position == self.cursor { "7;" } else { "" },
                if row.stale { "2;" } else { "" }
            );
            let age = if row.stale {
                ago(at.saturating_sub(row.at))
            } else {
                String::new()
            };
            let key = cut(&row.key, keys);
            let mut said = row.why.lines();
            let why = said.next().unwrap_or_default();
            let rest = cut(
                &format!(" {age:>AGE$} {key:<keys$}  {why:<width$}"),
                width.saturating_sub(4),
            );
            lines.push((
                position,
                format!("\x1b[0;{style}{color}m{word:<4}\x1b[0;{style}39m{rest}\x1b[0m"),
            ));
            if row.state == Some(State::Fail) {
                for more in said {
                    let more = cut(&format!("{:indent$}{more:<width$}", ""), width);
                    lines.push((position, format!("\x1b[0;{style}39m{more}\x1b[0m")));
                }
            }
        }
        lines
    }

    fn frame(&mut self, (width, height): (usize, usize)) -> String {
        self.resolve();
        let lines = self.lines(width, now());
        let room = height.saturating_sub(1).max(1);
        let first = lines.iter().position(|(row, _)| *row == self.cursor).unwrap_or(0);
        let last = lines.iter().rposition(|(row, _)| *row == self.cursor).unwrap_or(0);
        if last >= self.top + room {
            self.top = (last + 1 - room).min(first);
        }
        self.top = self.top.min(first).min(lines.len().saturating_sub(room));
        let header: String = self.header().chars().take(width).collect();
        let mut frame = format!("\x1b[H\x1b[1m{header}\x1b[0m\x1b[K");
        for (_, line) in lines.iter().skip(self.top).take(room) {
            let _ = write!(frame, "\r\n{line}\x1b[K");
        }
        frame + "\x1b[J"
    }

    fn go(&mut self, key: &Key, height: usize) {
        self.resolve();
        let page = height.saturating_sub(2).max(1);
        let last = self.rows.len().saturating_sub(1);
        self.cursor = match key {
            Key::Down => self.cursor.saturating_add(1),
            Key::Up => self.cursor.saturating_sub(1),
            Key::PageDown => self.cursor.saturating_add(page),
            Key::PageUp => self.cursor.saturating_sub(page),
            Key::Top => 0,
            Key::Bottom => last,
            _ => self.cursor,
        }
        .min(last);
        self.selected = self.sorted().get(self.cursor).map(|row| row.key.clone());
    }

    fn find(&mut self, which: &Find) {
        let Some(pattern) = self.pattern.clone() else {
            self.notice = Some("no search yet: / starts one".to_owned());
            return;
        };
        self.resolve();
        let sorted = self.sorted();
        let (count, cursor) = (sorted.len(), self.cursor);
        let found = (0..count)
            .map(|step| match which {
                Find::First => step,
                Find::Next => (cursor + 1 + step) % count,
                Find::Previous => (cursor + 2 * count - 1 - step) % count,
            })
            .find(|position| matches(sorted[*position], &pattern))
            .map(|position| (position, sorted[position].key.clone()));
        match found {
            Some((position, key)) => {
                self.cursor = position;
                self.selected = Some(key);
            }
            None => self.notice = Some(format!("no row has {pattern}")),
        }
    }

    fn press(&mut self, key: Key, height: usize) -> Action {
        self.notice = None;
        if let Some(text) = &mut self.search {
            match key {
                Key::Char(c) => text.push(c),
                Key::Backspace => {
                    text.pop();
                }
                Key::Enter => {
                    let text = self.search.take().unwrap_or_default();
                    if !text.is_empty() {
                        self.pattern = Some(text);
                    }
                    self.find(&Find::First);
                }
                Key::Escape | Key::Interrupt => self.search = None,
                motion => self.go(&motion, height),
            }
            return Action::Stay;
        }
        match key {
            Key::Char('q') | Key::Interrupt => return Action::Quit,
            Key::Enter => {
                self.resolve();
                self.selected = self.sorted().get(self.cursor).map(|row| row.key.clone());
                return Action::Rerun;
            }
            Key::Char('r') => return Action::RerunAll,
            Key::Char('/') => self.search = Some(String::new()),
            Key::Char('n') => self.find(&Find::Next),
            Key::Char('N') => self.find(&Find::Previous),
            Key::Char('j') => self.go(&Key::Down, height),
            Key::Char('k') => self.go(&Key::Up, height),
            Key::Char(' ') => self.go(&Key::PageDown, height),
            Key::Char('b') => self.go(&Key::PageUp, height),
            Key::Char('g') => self.go(&Key::Top, height),
            Key::Char('G') => self.go(&Key::Bottom, height),
            motion => self.go(&motion, height),
        }
        Action::Stay
    }
}

struct Terminal {
    saved: libc::termios,
    shown: String,
}

impl Terminal {
    fn enter() -> Result<Self, Error> {
        if !std::io::stdout().is_terminal() || !std::io::stdin().is_terminal() {
            return Err(Error::new(
                "o11n dashboard draws on a terminal: o11n status and o11n reach print lines",
            ));
        }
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
        let terminal = Self {
            saved,
            shown: String::new(),
        };
        Terminal::write("\x1b[?1049h\x1b[?25l");
        Ok(terminal)
    }

    fn draw(&mut self, frame: String) {
        if frame != self.shown {
            Self::write(&frame);
            self.shown = frame;
        }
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

fn byte() -> Option<u8> {
    let mut byte = 0u8;
    loop {
        // SAFETY: reads at most one byte into byte.
        match unsafe { libc::read(libc::STDIN_FILENO, (&raw mut byte).cast(), 1) } {
            1 => return Some(byte),
            -1 if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted => {}
            _ => return None,
        }
    }
}

// Fact: a terminal sends an escape sequence at once, so an escape with nothing after it is the key alone.
fn pending() -> bool {
    let mut poll = libc::pollfd {
        fd: libc::STDIN_FILENO,
        events: libc::POLLIN,
        revents: 0,
    };
    // SAFETY: polls the one pollfd given.
    unsafe { libc::poll(&raw mut poll, 1, 30) > 0 }
}

fn keys(sender: &mpsc::Sender<Key>) {
    while let Some(first) = byte() {
        let key = match first {
            3 | 4 => Key::Interrupt,
            b'\r' | b'\n' => Key::Enter,
            0x7f | 8 => Key::Backspace,
            14 => Key::Down,
            16 => Key::Up,
            6 => Key::PageDown,
            2 => Key::PageUp,
            0x1b if !pending() => Key::Escape,
            0x1b => match (byte(), byte()) {
                (Some(b'[' | b'O'), Some(b'B')) => Key::Down,
                (Some(b'[' | b'O'), Some(b'A')) => Key::Up,
                (Some(b'[' | b'O'), Some(b'H')) => Key::Top,
                (Some(b'[' | b'O'), Some(b'F')) => Key::Bottom,
                (Some(b'['), Some(page @ (b'5' | b'6'))) if byte() == Some(b'~') => {
                    if page == b'5' {
                        Key::PageUp
                    } else {
                        Key::PageDown
                    }
                }
                _ => continue,
            },
            0x20..0x7f => Key::Char(char::from(first)),
            0xc0.. => {
                let length = match first {
                    0xf0.. => 4,
                    0xe0.. => 3,
                    _ => 2,
                };
                let mut bytes = vec![first];
                bytes.extend((1..length).map_while(|_| byte()));
                match String::from_utf8(bytes).ok().and_then(|text| text.chars().next()) {
                    Some(c) => Key::Char(c),
                    None => continue,
                }
            }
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

fn quit(board: &Board, path: Option<&Path>, reached: &[String], quit_early: bool) -> Result<(), Error> {
    let mut fails: Vec<&Row> = board
        .rows
        .iter()
        .filter(|row| !row.stale && row.state == Some(State::Fail))
        .collect();
    fails.sort_by_key(|row| row.order);
    for row in &fails {
        println!("{} fail: {}", row.key, row.why.replace('\n', "\n  "));
    }
    if let Err(error) = write_cache(path, board, reached) {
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

impl Org {
    pub fn dashboard(&self, groups: &[String]) -> Result<(), Error> {
        let mut terminal = Terminal::enter()?;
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
        let (key_sender, key_receiver) = mpsc::channel();
        std::thread::spawn(move || keys(&key_sender));
        let (check_sender, check_receiver) = mpsc::channel();
        let (reach_sender, reach_receiver) = mpsc::channel();
        let mut reached = Vec::new();
        let mut quit_early = false;
        let mut ticket = 0;
        let runs = AtomicU64::new(ticket);
        std::thread::scope(|scope| {
            let probe = |ticket: u64, index: usize| {
                let sender = reach_sender.clone();
                let (acting, host) = (&acting, &reaching[index]);
                scope.spawn(move || {
                    let said = match acting {
                        Some(Ok(acting)) => self.probe(host, acting, false),
                        Some(Err(error)) => Err(Error::new(error.to_string())),
                        None => return,
                    };
                    let _ = sender.send((ticket, index, said));
                });
            };
            let run_all = |ticket: u64| {
                runs.store(ticket, Ordering::Relaxed);
                self.spawn_checks(scope, &planned, ticket, &runs, &check_sender);
                (0..reaching.len()).for_each(|index| probe(ticket, index));
            };
            run_all(ticket);
            loop {
                let size = Terminal::size();
                let action = match key_receiver.recv_timeout(Duration::from_millis(50)) {
                    Ok(key) => board.press(key, size.1),
                    Err(mpsc::RecvTimeoutError::Disconnected) => Action::Quit,
                    Err(mpsc::RecvTimeoutError::Timeout) => Action::Stay,
                };
                match action {
                    Action::Quit => break,
                    Action::RerunAll => {
                        ticket += 1;
                        board.rerun(ticket, None);
                        run_all(ticket);
                    }
                    Action::Rerun => {
                        ticket += 1;
                        let origin = board.selection();
                        board.rerun(ticket, origin);
                        match origin {
                            Some(Origin::Check(index)) => {
                                let (sender, (id, check)) = (check_sender.clone(), &planned[index]);
                                scope.spawn(move || {
                                    let _ = sender.send((ticket, index, self.check(id, check)));
                                });
                            }
                            Some(Origin::Reach(index)) => probe(ticket, index),
                            None => {}
                        }
                    }
                    Action::Stay => {}
                }
                for (ticket, index, outcome) in check_receiver.try_iter() {
                    board.checked(ticket, index, outcome);
                }
                for (ticket, index, said) in reach_receiver.try_iter() {
                    let host = &reaching[index];
                    if board.reached(ticket, index, self.told(host, said)) && !reached.contains(host) {
                        reached.push(host.clone());
                    }
                }
                terminal.draw(board.frame(size));
            }
            drop(terminal);
            quit_early = !board.done();
            runs.store(u64::MAX, Ordering::Relaxed);
            if quit_early && !stop_children() {
                util::log("waits for the checks under way");
            }
        });
        ssh::close();
        quit(&board, path.as_deref(), &reached, quit_early)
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
                .map(|(_, line)| plain(line).trim_end().to_owned())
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
        board.checked(0, 0, Outcome::Fail("no answer\nfrom alpha".to_owned()));
        board.checked(0, 1, Outcome::Ok);
        board.reached(
            0,
            0,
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
            plain(&board.lines(40, now())[0].1).trim_end(),
            "fail      host-alpha ssh-k  no answer"
        );
        assert!(!board.done());
        assert!(plain(&board.frame((80, 3))).starts_with("1 fail  0 skip  2 ok  1 running · j/k moves"));
    }

    #[test]
    fn the_cursor_stays_on_its_row_and_a_rerun_takes_the_answer_to_it_alone() {
        let mut board = Board::new(
            vec!["host-alpha ssh-key".to_owned(), "host-alpha version".to_owned()],
            &[],
            &BTreeMap::new(),
        );
        board.checked(0, 0, Outcome::Ok);
        board.checked(0, 1, Outcome::Ok);
        board.go(&Key::Down, 24);
        assert!(board.selection() == Some(Origin::Check(1)));
        let highlighted = |board: &mut Board| {
            board.frame((80, 24));
            let lines = board.lines(80, now());
            lines
                .iter()
                .find(|(_, line)| line.contains("\x1b[0;7;"))
                .map(|(_, line)| plain(line).trim_end().to_owned())
        };
        assert_eq!(highlighted(&mut board).as_deref(), Some("ok        host-alpha version"));

        board.rerun(1, Some(Origin::Check(1)));
        assert_eq!(highlighted(&mut board).as_deref(), Some("ok     0s host-alpha version"));
        board.checked(0, 1, Outcome::Fail("late".to_owned()));
        board.checked(1, 1, Outcome::Fail("runs another tree".to_owned()));
        assert_eq!(
            highlighted(&mut board).as_deref(),
            Some("fail      host-alpha version  runs another tree")
        );
        assert!(board.selection() == Some(Origin::Check(1)));

        board.rerun(2, None);
        assert!(!board.done());
        board.checked(2, 0, Outcome::Ok);
        board.checked(2, 1, Outcome::Ok);
        assert!(board.done());
    }

    #[test]
    fn a_search_finds_the_first_row_that_has_it_and_n_and_shift_n_the_next_and_previous_without_rerunning() {
        let mut board = Board::new(
            vec![
                "host-alpha ssh-key".to_owned(),
                "host-alpha version".to_owned(),
                "host-beta ssh-key".to_owned(),
            ],
            &[],
            &BTreeMap::new(),
        );
        board.checked(0, 0, Outcome::Ok);
        board.checked(0, 1, Outcome::Fail("runs another tree".to_owned()));
        board.checked(0, 2, Outcome::Ok);
        let selected = |board: &mut Board| {
            board.selection().map(|origin| match origin {
                Origin::Check(index) | Origin::Reach(index) => index,
            })
        };
        let type_in = |board: &mut Board, text: &str| -> Vec<bool> {
            text.chars()
                .map(|c| {
                    let key = if c == '\n' { Key::Enter } else { Key::Char(c) };
                    matches!(board.press(key, 24), Action::Stay)
                })
                .collect()
        };
        assert!(type_in(&mut board, "/sSh-key rq").iter().all(|stays| *stays));
        assert!(board.header().starts_with("/sSh-key rq ·"));
        for _ in 0..3 {
            board.press(Key::Backspace, 24);
        }
        type_in(&mut board, "\n");
        assert_eq!(board.pattern.as_deref(), Some("sSh-key"));
        assert_eq!(board.notice.as_deref(), Some("no row has sSh-key"));

        type_in(&mut board, "/ssh-key\n");
        assert_eq!(selected(&mut board), Some(0));
        assert!(board.done());
        board.press(Key::Char('n'), 24);
        assert_eq!(selected(&mut board), Some(2));
        board.press(Key::Char('n'), 24);
        assert_eq!(selected(&mut board), Some(0));
        board.press(Key::Char('N'), 24);
        assert_eq!(selected(&mut board), Some(2));

        type_in(&mut board, "/ANOTHER");
        board.press(Key::Escape, 24);
        assert!(board.search.is_none());
        assert_eq!(board.pattern.as_deref(), Some("ssh-key"));
        type_in(&mut board, "/another\n");
        assert_eq!(selected(&mut board), Some(1));
        assert!(matches!(board.press(Key::Enter, 24), Action::Rerun));
    }
}
