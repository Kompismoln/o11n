use crate::http::{Request, Response};
use crate::ingest::{self, Format};
use crate::store::{self, Query};
use crate::time;
use postgres::Client;
use serde_json::json;

const LIMIT: i64 = 10_000;
const MAX_LIMIT: i64 = 100_000;

// Dependency: nginx passes the gate's X-User, and its X-Device for a device's password, over what the request had.
pub fn handle(db: &mut Client, request: &Request) -> Response {
    let Some(user) = request.header("x-user").filter(|user| !user.is_empty()) else {
        return Response::text(401, "No user: nginx passes the gate's X-User.");
    };
    let device = request.header("x-device").filter(|device| !device.is_empty());
    match (request.method.as_str(), request.path.as_str()) {
        ("POST", "/owntracks") => ingest(db, user, device, Format::OwnTracks, &request.body),
        ("POST", "/overland") => ingest(db, user, device, Format::Overland, &request.body),
        ("GET", "/api/fixes") => match query(request) {
            Ok(query) => answer(store::fixes(db, user, &query), Response::geojson),
            Err(error) => Response::text(400, &error),
        },
        ("GET", "/api/last") => answer(store::last(db, user), Response::geojson),
        ("GET", "/api/devices") => answer(store::devices(db, user), |value| Response::json(200, value)),
        _ => Response::text(404, "Not found."),
    }
}

fn answer(
    result: Result<serde_json::Value, postgres::Error>,
    respond: impl Fn(&serde_json::Value) -> Response,
) -> Response {
    match result {
        Ok(value) => respond(&value),
        Err(error) => {
            eprintln!("location: {error}");
            Response::text(500, "The database failed.")
        }
    }
}

// Fact: OwnTracks takes a 2xx as received, and an array as what to show of its friends; Overland takes only
// {"result":"ok"} as received, and shows an "error" it's answered.
fn ingest(db: &mut Client, user: &str, device: Option<&str>, format: Format, body: &[u8]) -> Response {
    let refuse = |status, error: &str| match format {
        Format::OwnTracks => Response::text(status, error),
        Format::Overland => Response::json(status, &json!({ "error": error })),
    };
    // Policy: locations are a device's to send, with the password the gate gave it, so that no page a browser is on can.
    let Some(device) = device else {
        return refuse(
            403,
            "Only a device sends locations, with the password the gate gives it.",
        );
    };
    let batch = match format {
        Format::OwnTracks => ingest::owntracks(body),
        Format::Overland => ingest::overland(body),
    };
    let batch = match batch {
        Ok(batch) => batch,
        Err(error) => return refuse(400, &error),
    };
    if let Err(error) = store::store(db, user, device, format, &batch) {
        eprintln!("location: storing {}'s {} batch: {error}", user, format.name());
        return refuse(500, "The locations couldn't be stored.");
    }
    match format {
        Format::OwnTracks => Response::json(200, &json!([])),
        Format::Overland => Response::json(200, &json!({ "result": "ok" })),
    }
}

fn query(request: &Request) -> Result<Query, String> {
    let time = |name: &str| -> Result<Option<f64>, String> {
        request
            .param(name)
            .map(|text| {
                time::parse(&text).ok_or(format!(
                    "{name} is no time: give an RFC 3339 time or seconds since the epoch."
                ))
            })
            .transpose()
    };
    let bbox = request
        .param("bbox")
        .map(|text| {
            let parts: Vec<f64> = text.split(',').filter_map(|part| part.trim().parse().ok()).collect();
            match parts[..] {
                [west, south, east, north]
                    if (-180.0..=180.0).contains(&west)
                        && (-180.0..=180.0).contains(&east)
                        && (-90.0..=90.0).contains(&south)
                        && (-90.0..=90.0).contains(&north)
                        && west <= east
                        && south <= north =>
                {
                    Ok([west, south, east, north])
                }
                _ => Err("bbox is no box: give west,south,east,north in degrees, west of east; query each side of the antimeridian apart.".to_string()),
            }
        })
        .transpose()?;
    let after = request
        .param("after")
        .map(|text| {
            text.split_once('.')
                .and_then(|(micros, id)| Some((micros.parse().ok()?, id.parse().ok()?)))
                .ok_or("after is no cursor: give the next of the answer before.".to_string())
        })
        .transpose()?;
    let limit = request
        .param("limit")
        .map(|text| match text.parse() {
            Ok(limit) if (1..=MAX_LIMIT).contains(&limit) => Ok(limit),
            _ => Err(format!("limit is no number from 1 to {MAX_LIMIT}.")),
        })
        .transpose()?
        .unwrap_or(LIMIT);
    let payload = match request.param("payload").as_deref() {
        None | Some("false") => false,
        Some("true") => true,
        Some(_) => return Err("payload is true or false.".to_string()),
    };
    Ok(Query {
        from: time("from")?,
        to: time("to")?,
        device: request.param("device"),
        bbox,
        after,
        limit,
        payload,
    })
}
