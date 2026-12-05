mod app;
mod http;
mod ingest;
mod store;
#[cfg(test)]
mod tests;
mod time;

use serde::Deserialize;
use std::io::Read;
use std::os::fd::FromRawFd;
use std::os::unix::net::UnixListener;
use std::process::ExitCode;
use std::sync::Arc;

// Fact: Overland posts up to 1000 locations at a time, of a kilobyte or less each.
const MAX_BODY: u64 = 16 * 1024 * 1024;
const WORKERS: usize = 4;
const PING: std::time::Duration = std::time::Duration::from_secs(5);
// Fact: systemd passes the first socket it listens on for a service as file descriptor 3.
const LISTEN_FD: i32 = 3;

#[derive(Deserialize)]
#[serde(rename_all = "kebab-case", deny_unknown_fields)]
struct Config {
    database: String,
    listen: Option<String>,
}

fn listener(config: &Config) -> Result<tiny_http::Server, String> {
    let activated = std::env::var("LISTEN_PID").ok() == Some(std::process::id().to_string())
        && std::env::var("LISTEN_FDS").ok().as_deref() == Some("1");
    let server = if activated {
        // SAFETY: systemd passed this process its listening socket as LISTEN_FD, which nothing else in it owns.
        let socket = unsafe { UnixListener::from_raw_fd(LISTEN_FD) };
        tiny_http::Server::from_listener(socket, None)
    } else {
        let Some(path) = &config.listen else {
            return Err("no listen in the config, and no socket from systemd".to_string());
        };
        if path.starts_with('/') {
            tiny_http::Server::http_unix(std::path::Path::new(path))
        } else {
            tiny_http::Server::http(path)
        }
    };
    server.map_err(|error| error.to_string())
}

fn connect(database: &str) -> Result<postgres::Client, String> {
    postgres::Client::connect(database, postgres::NoTls).map_err(|error| format!("connecting to the database: {error}"))
}

fn start() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    let (Some(path), None) = (args.next(), args.next()) else {
        return Err("usage: location <config.json>".to_string());
    };
    let config: Config = serde_json::from_slice(&std::fs::read(&path).map_err(|error| format!("{path}: {error}"))?)
        .map_err(|error| format!("{path}: {error}"))?;
    connect(&config.database)?
        .batch_execute(store::SCHEMA)
        .map_err(|error| format!("making the schema: {error}"))?;
    let server = Arc::new(listener(&config)?);
    let database = Arc::new(config.database);
    let workers: Vec<_> = (0..WORKERS)
        .map(|_| {
            let (server, database) = (server.clone(), database.clone());
            std::thread::spawn(move || {
                let mut db = None;
                while let Ok(request) = server.recv() {
                    // Policy: a connection that doesn't answer, as the database restarted, is made anew for the
                    // request, which it would fail.
                    if db
                        .as_mut()
                        .is_none_or(|db: &mut postgres::Client| db.is_valid(PING).is_err())
                    {
                        db = connect(&database)
                            .inspect_err(|error| eprintln!("location: {error}"))
                            .ok();
                    }
                    serve(db.as_mut(), request);
                }
            })
        })
        .collect();
    for worker in workers {
        let _ = worker.join();
    }
    Err("the server stopped".to_string())
}

fn serve(db: Option<&mut postgres::Client>, mut incoming: tiny_http::Request) {
    let mut request = http::Request::new(incoming.method().as_str(), incoming.url());
    request.headers = incoming
        .headers()
        .iter()
        .map(|header| (header.field.as_str().to_string(), header.value.as_str().to_string()))
        .collect();
    let response = if incoming
        .as_reader()
        .take(MAX_BODY + 1)
        .read_to_end(&mut request.body)
        .is_err()
    {
        http::Response::text(400, "The request's body couldn't be read.")
    } else if request.body.len() as u64 > MAX_BODY {
        http::Response::text(413, "Too large.")
    } else if let Some(db) = db {
        app::handle(db, &request)
    } else {
        http::Response::text(503, "The database can't be reached.")
    };
    let mut reply = tiny_http::Response::from_data(response.body).with_status_code(response.status);
    if let Ok(header) = tiny_http::Header::from_bytes(&b"Content-Type"[..], response.content_type.as_bytes()) {
        reply.add_header(header);
    }
    let _ = incoming.respond(reply);
}

fn main() -> ExitCode {
    match start() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("location: {error}");
            ExitCode::FAILURE
        }
    }
}
