use crate::app::handle;
use crate::http::{Request, Response};
use crate::ingest::{self, Fix, Message};
use crate::store::SCHEMA;
use crate::time;
use serde_json::{Value, json};
use std::sync::Once;

#[test]
fn times_are_rfc_3339_or_seconds() {
    assert_eq!(time::parse("1700000000"), Some(1_700_000_000.0));
    assert_eq!(time::parse("1700000000.25"), Some(1_700_000_000.25));
    assert_eq!(time::parse("2023-11-14T22:13:20Z"), Some(1_700_000_000.0));
    assert_eq!(time::parse("2023-11-14T22:13:20.5Z"), Some(1_700_000_000.5));
    assert_eq!(time::parse("2023-11-15T00:13:20+02:00"), Some(1_700_000_000.0));
    assert_eq!(time::parse("2023-11-14T15:13:20-0700"), Some(1_700_000_000.0));
    assert_eq!(time::parse("2024-02-29T00:00:00Z"), Some(1_709_164_800.0));
    assert_eq!(time::parse("1969-12-31T23:59:59Z"), Some(-1.0));
    for wrong in [
        "",
        "now",
        "2023-02-29T00:00:00Z",
        "2023-11-14T24:00:00Z",
        "2023-11-14T22:13:20",
        "2023-11-14T22:13:20+2",
        "2023-11-14T22:13:20.Z",
        "+023-11-14T22:13:20Z",
        "1e300",
        "NaN",
    ] {
        assert_eq!(time::parse(wrong), None, "{wrong}");
    }
}

#[test]
fn an_owntracks_location_is_a_fix() {
    let body = br#"{"_type":"location","tst":1700000000,"lat":59.33,"lon":18.06,"acc":12,"alt":30,"vac":4,"vel":36,"cog":90,"batt":80,"tid":"al","conn":"w"}"#;
    let batch = ingest::owntracks(body).unwrap();
    assert_eq!(
        batch.fixes,
        vec![Fix {
            time: 1_700_000_000.0,
            lat: 59.33,
            lon: 18.06,
            accuracy: Some(12.0),
            altitude: Some(30.0),
            vertical_accuracy: Some(4.0),
            speed: Some(10.0),
            course: Some(90.0),
            battery: Some(80.0),
            payload: serde_json::from_slice(body).unwrap(),
        }]
    );
    assert_eq!(batch.messages, vec![]);
}

#[test]
fn owntracks_messages_but_fixes_are_kept_as_they_came() {
    let transition = json!({ "_type": "transition", "event": "enter", "desc": "Home", "tst": 1_700_000_000 });
    let nowhere = json!({ "_type": "location", "tst": 1_700_000_000, "lat": 91.0, "lon": 18.06 });
    for payload in [transition, nowhere] {
        let batch = ingest::owntracks(payload.to_string().as_bytes()).unwrap();
        assert_eq!(batch.fixes, vec![]);
        assert_eq!(
            batch.messages,
            vec![Message {
                kind: payload["_type"].as_str().unwrap().to_string(),
                payload
            }]
        );
    }
    assert_eq!(ingest::owntracks(b"").unwrap(), ingest::Batch::default());
    assert!(ingest::owntracks(b"[]").is_err());
    assert!(ingest::owntracks(b"{").is_err());
}

fn overland_location(timestamp: &str, lon: f64, lat: f64) -> Value {
    json!({
        "type": "Feature",
        "geometry": { "type": "Point", "coordinates": [lon, lat] },
        "properties": {
            "timestamp": timestamp,
            "altitude": 30,
            "speed": 1.5,
            "course": -1,
            "horizontal_accuracy": 5,
            "vertical_accuracy": -1,
            "motion": ["walking"],
            "battery_level": 0.5,
            "device_id": "phone"
        }
    })
}

#[test]
fn an_overland_batch_has_fixes_and_messages() {
    let trip = json!({
        "type": "Feature",
        "geometry": { "type": "Point", "coordinates": [18.07, 59.34] },
        "properties": { "timestamp": "2023-11-14T22:20:00Z", "type": "trip", "mode": "bicycle", "distance": 1200 }
    });
    let visit = json!({
        "type": "Feature",
        "geometry": { "type": "Point", "coordinates": [18.07, 59.34] },
        "properties": { "timestamp": "2023-11-14T22:30:00Z", "action": "visit" }
    });
    let current = overland_location("2023-11-14T22:40:00Z", 18.08, 59.35);
    let body = json!({
        "locations": [overland_location("2023-11-14T22:13:20Z", 18.06, 59.33), trip, visit],
        "current": current,
        "trip": { "mode": "bicycle", "distance": 1000 }
    });
    let batch = ingest::overland(body.to_string().as_bytes()).unwrap();
    assert_eq!(
        batch
            .fixes
            .iter()
            .map(|fix| (
                fix.time,
                fix.lat,
                fix.lon,
                fix.accuracy,
                fix.altitude,
                fix.speed,
                fix.course,
                fix.battery
            ))
            .collect::<Vec<_>>(),
        vec![
            (
                1_700_000_000.0,
                59.33,
                18.06,
                Some(5.0),
                None,
                Some(1.5),
                None,
                Some(50.0)
            ),
            (
                1_700_001_600.0,
                59.35,
                18.08,
                Some(5.0),
                None,
                Some(1.5),
                None,
                Some(50.0)
            ),
        ]
    );
    assert_eq!(
        batch.messages,
        vec![
            Message {
                kind: "trip".to_string(),
                payload: trip
            },
            Message {
                kind: "visit".to_string(),
                payload: visit
            },
        ]
    );
    assert!(ingest::overland(b"{}").is_err());
}

// Dependency: LOCATION_TEST_DATABASE names a database with postgis, as packages/location.nix's check makes.
fn database() -> postgres::Client {
    static SCHEMA_MADE: Once = Once::new();
    let url = std::env::var("LOCATION_TEST_DATABASE")
        .expect("LOCATION_TEST_DATABASE, a connection string of a database with postgis");
    let mut db = postgres::Client::connect(&url, postgres::NoTls).unwrap();
    SCHEMA_MADE.call_once(|| db.batch_execute(SCHEMA).unwrap());
    db
}

fn request(method: &str, target: &str, headers: &[(&str, &str)], body: &[u8]) -> Response {
    let mut request = Request::new(method, target);
    request.headers = headers
        .iter()
        .map(|(name, value)| ((*name).to_string(), (*value).to_string()))
        .collect();
    request.body = body.to_vec();
    handle(&mut database(), &request)
}

fn body(response: &Response) -> Value {
    serde_json::from_slice(&response.body).unwrap()
}

fn owntracks(user: &str, device: &str, tst: i64, lat: f64, lon: f64) -> Response {
    request(
        "POST",
        "/owntracks",
        &[("X-User", user), ("X-Device", device)],
        json!({ "_type": "location", "tst": tst, "lat": lat, "lon": lon, "acc": 10 })
            .to_string()
            .as_bytes(),
    )
}

fn fixes(user: &str, query: &str) -> Value {
    let response = request("GET", &format!("/api/fixes?{query}"), &[("X-User", user)], b"");
    assert_eq!(response.status, 200, "{}", String::from_utf8_lossy(&response.body));
    assert_eq!(response.content_type, "application/geo+json");
    body(&response)
}

fn times(collection: &Value) -> Vec<&str> {
    collection["features"]
        .as_array()
        .unwrap()
        .iter()
        .map(|feature| feature["properties"]["time"].as_str().unwrap())
        .collect()
}

#[test]
fn fixes_are_stored_once_and_answered_as_geojson() {
    let response = owntracks("alice-once", "phone", 1_700_000_000, 59.33, 18.06);
    assert_eq!((response.status, body(&response)), (200, json!([])));
    owntracks("alice-once", "phone", 1_700_000_000, 59.33, 18.06);
    owntracks("alice-once", "phone", 1_700_000_000, 59.34, 18.06);
    let answer = fixes("alice-once", "");
    assert_eq!(answer["type"], "FeatureCollection");
    assert_eq!(answer["next"], Value::Null);
    let features = answer["features"].as_array().unwrap();
    assert_eq!(features.len(), 2);
    assert_eq!(features[0]["type"], "Feature");
    assert_eq!(
        features[0]["geometry"],
        json!({ "type": "Point", "coordinates": [18.06, 59.33] })
    );
    assert_eq!(
        features[0]["properties"],
        json!({
            "time": "2023-11-14T22:13:20.000000Z",
            "device": "phone",
            "format": "owntracks",
            "accuracy": 10.0,
        })
    );
}

#[test]
fn overland_is_told_its_batch_is_received() {
    let batch = json!({ "locations": [overland_location("2023-11-14T22:13:20Z", 18.06, 59.33)] });
    let headers = [("X-User", "alice-overland"), ("X-Device", "phone")];
    for _ in 0..2 {
        let response = request("POST", "/overland", &headers, batch.to_string().as_bytes());
        assert_eq!((response.status, body(&response)), (200, json!({ "result": "ok" })));
    }
    let answer = fixes("alice-overland", "payload=true");
    assert_eq!(answer["features"].as_array().unwrap().len(), 1);
    assert_eq!(answer["features"][0]["properties"]["payload"], batch["locations"][0]);
    let response = request("POST", "/overland", &headers, b"{}");
    assert_eq!(response.status, 400);
    assert!(body(&response)["error"].as_str().unwrap().contains("no locations"));
}

#[test]
fn only_a_device_sends_locations() {
    let fix = json!({ "_type": "location", "tst": 1_700_000_000, "lat": 59.33, "lon": 18.06 });
    let response = request(
        "POST",
        "/owntracks",
        &[("X-User", "alice-browser")],
        fix.to_string().as_bytes(),
    );
    assert_eq!(response.status, 403);
    let response = request(
        "POST",
        "/owntracks",
        &[("X-Device", "phone")],
        fix.to_string().as_bytes(),
    );
    assert_eq!(response.status, 401);
    assert_eq!(fixes("alice-browser", "")["features"], json!([]));
}

#[test]
fn a_user_has_only_their_own_fixes() {
    owntracks("alice-own", "phone", 1_700_000_000, 59.33, 18.06);
    owntracks("bob-own", "phone", 1_700_000_000, 59.33, 18.06);
    assert_eq!(fixes("alice-own", "")["features"].as_array().unwrap().len(), 1);
    assert_eq!(fixes("carol-own", "")["features"], json!([]));
}

#[test]
fn fixes_are_found_by_time_device_and_box() {
    let user = "alice-query";
    owntracks(user, "phone", 1_700_000_000, 59.33, 18.06);
    owntracks(user, "phone", 1_700_000_060, 57.70, 11.97);
    owntracks(user, "watch", 1_700_000_120, 59.33, 18.07);
    assert_eq!(
        times(&fixes(user, "from=2023-11-14T22:14:00Z&to=1700000120")),
        vec!["2023-11-14T22:14:20.000000Z"]
    );
    assert_eq!(fixes(user, "device=watch")["features"].as_array().unwrap().len(), 1);
    assert_eq!(
        times(&fixes(user, "bbox=17,59,19,60")),
        vec!["2023-11-14T22:13:20.000000Z", "2023-11-14T22:15:20.000000Z"]
    );
    for wrong in [
        "from=yesterday",
        "bbox=19,59,17,60",
        "bbox=1,2,3",
        "limit=0",
        "after=x",
        "payload=yes",
    ] {
        let response = request("GET", &format!("/api/fixes?{wrong}"), &[("X-User", user)], b"");
        assert_eq!(response.status, 400, "{wrong}");
    }
}

#[test]
fn fixes_come_a_page_at_a_time() {
    let user = "alice-pages";
    for minute in 0..5 {
        owntracks(user, "phone", 1_700_000_000 + minute * 60, 59.33, 18.06);
    }
    owntracks(user, "watch", 1_700_000_120, 59.33, 18.06);
    let mut seen = Vec::new();
    let mut query = "limit=2".to_string();
    loop {
        let page = fixes(user, &query);
        seen.extend(times(&page).into_iter().map(str::to_string));
        let Some(next) = page["next"].as_str() else { break };
        query = format!("limit=2&after={next}");
    }
    assert_eq!(
        seen,
        vec![
            "2023-11-14T22:13:20.000000Z",
            "2023-11-14T22:14:20.000000Z",
            "2023-11-14T22:15:20.000000Z",
            "2023-11-14T22:15:20.000000Z",
            "2023-11-14T22:16:20.000000Z",
            "2023-11-14T22:17:20.000000Z",
        ]
    );
}

#[test]
fn each_device_has_its_last_fix() {
    let user = "alice-last";
    owntracks(user, "phone", 1_700_000_000, 59.33, 18.06);
    owntracks(user, "phone", 1_700_000_060, 59.34, 18.06);
    owntracks(user, "watch", 1_700_000_030, 59.35, 18.06);
    let response = request("GET", "/api/last", &[("X-User", user)], b"");
    assert_eq!(
        times(&body(&response)),
        vec!["2023-11-14T22:14:20.000000Z", "2023-11-14T22:13:50.000000Z"]
    );
    let response = request("GET", "/api/devices", &[("X-User", user)], b"");
    assert_eq!(
        body(&response),
        json!([
            { "device": "phone", "fixes": 2, "first": "2023-11-14T22:13:20.000000Z", "last": "2023-11-14T22:14:20.000000Z" },
            { "device": "watch", "fixes": 1, "first": "2023-11-14T22:13:50.000000Z", "last": "2023-11-14T22:13:50.000000Z" },
        ])
    );
}

#[test]
fn messages_are_stored_once() {
    let user = "alice-messages";
    let transition = json!({ "_type": "transition", "event": "leave", "desc": "Home", "tst": 1_700_000_000 });
    for _ in 0..2 {
        let response = request(
            "POST",
            "/owntracks",
            &[("X-User", user), ("X-Device", "phone")],
            transition.to_string().as_bytes(),
        );
        assert_eq!(response.status, 200);
    }
    let kept: Vec<(String, Value)> = database()
        .query("select kind, payload from message where username = $1", &[&user])
        .unwrap()
        .iter()
        .map(|row| (row.get(0), row.get(1)))
        .collect();
    assert_eq!(kept, vec![("transition".to_string(), transition)]);
}
