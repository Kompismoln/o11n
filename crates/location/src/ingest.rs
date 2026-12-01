use crate::time;
use serde_json::Value;

#[derive(Clone, Copy)]
pub enum Format {
    OwnTracks,
    Overland,
}

impl Format {
    pub fn name(self) -> &'static str {
        match self {
            Format::OwnTracks => "owntracks",
            Format::Overland => "overland",
        }
    }
}

#[derive(Debug, PartialEq)]
pub struct Fix {
    pub time: f64,
    pub lat: f64,
    pub lon: f64,
    pub accuracy: Option<f64>,
    pub altitude: Option<f64>,
    pub vertical_accuracy: Option<f64>,
    pub speed: Option<f64>,
    pub course: Option<f64>,
    pub battery: Option<f64>,
    pub payload: Value,
}

#[derive(Debug, PartialEq)]
pub struct Message {
    pub kind: String,
    pub payload: Value,
}

#[derive(Debug, Default, PartialEq)]
pub struct Batch {
    pub fixes: Vec<Fix>,
    pub messages: Vec<Message>,
}

struct Measures {
    accuracy: Option<f64>,
    altitude: Option<f64>,
    vertical_accuracy: Option<f64>,
    speed: Option<f64>,
    course: Option<f64>,
    battery: Option<f64>,
}

// Fact: Core Location, which both apps read on iOS, gives a negative accuracy, speed, course or battery level for one
// it doesn't know, and a negative vertical accuracy for an altitude it doesn't know.
fn fix(time: f64, lat: f64, lon: f64, measures: &Measures, payload: &Value) -> Option<Fix> {
    let known = |value: Option<f64>| value.filter(|value| value.is_finite() && *value >= 0.0);
    if !(-90.0..=90.0).contains(&lat) || !(-180.0..=180.0).contains(&lon) {
        return None;
    }
    let vertical_accuracy = known(measures.vertical_accuracy);
    Some(Fix {
        time: time::valid(time)?,
        lat,
        lon,
        accuracy: known(measures.accuracy),
        altitude: measures.altitude.filter(|altitude| {
            altitude.is_finite() && measures.vertical_accuracy.is_none_or(|accuracy| accuracy >= 0.0)
        }),
        vertical_accuracy,
        speed: known(measures.speed),
        course: known(measures.course).filter(|course| *course <= 360.0),
        battery: known(measures.battery).filter(|battery| *battery <= 100.0),
        payload: payload.clone(),
    })
}

fn number(object: &Value, key: &str) -> Option<f64> {
    object.get(key).and_then(Value::as_f64)
}

// Policy: an OwnTracks location with a place and a time is a fix, and any other message is kept as it came.
pub fn owntracks(body: &[u8]) -> Result<Batch, String> {
    let mut batch = Batch::default();
    // Fact: OwnTracks posts an empty body as it deletes a friend.
    if body.iter().all(u8::is_ascii_whitespace) {
        return Ok(batch);
    }
    let payload: Value = serde_json::from_slice(body).map_err(|error| format!("The body isn't JSON: {error}."))?;
    let Some(kind) = payload.get("_type").and_then(Value::as_str) else {
        return Err("The body is no OwnTracks message: it has no _type.".to_string());
    };
    let found = (kind == "location")
        .then(|| {
            fix(
                number(&payload, "tst")?,
                number(&payload, "lat")?,
                number(&payload, "lon")?,
                &Measures {
                    accuracy: number(&payload, "acc"),
                    altitude: number(&payload, "alt"),
                    vertical_accuracy: number(&payload, "vac"),
                    speed: number(&payload, "vel").map(|kmh| kmh / 3.6),
                    course: number(&payload, "cog"),
                    battery: number(&payload, "batt"),
                },
                &payload,
            )
        })
        .flatten();
    match found {
        Some(fix) => batch.fixes.push(fix),
        None => batch.messages.push(Message {
            kind: kind.to_string(),
            payload,
        }),
    }
    Ok(batch)
}

fn overland_fix(feature: &Value) -> Option<Fix> {
    let properties = feature.get("properties")?;
    if properties.get("type").is_some() || properties.get("action").is_some() {
        return None;
    }
    let geometry = feature.get("geometry")?;
    if geometry.get("type")?.as_str()? != "Point" {
        return None;
    }
    let coordinates = geometry.get("coordinates")?.as_array()?;
    fix(
        time::parse(properties.get("timestamp")?.as_str()?)?,
        coordinates.get(1)?.as_f64()?,
        coordinates.first()?.as_f64()?,
        &Measures {
            accuracy: number(properties, "horizontal_accuracy"),
            altitude: number(properties, "altitude"),
            vertical_accuracy: number(properties, "vertical_accuracy"),
            speed: number(properties, "speed"),
            course: number(properties, "course"),
            battery: number(properties, "battery_level").map(|level| level * 100.0),
        },
        feature,
    )
}

// Policy: an Overland location that is a point with a time is a fix, and any other, such as a trip or a visit, is kept
// as it came.
pub fn overland(body: &[u8]) -> Result<Batch, String> {
    let payload: Value = serde_json::from_slice(body).map_err(|error| format!("The body isn't JSON: {error}."))?;
    let Some(locations) = payload.get("locations").and_then(Value::as_array) else {
        return Err("The body is no Overland batch: it has no locations.".to_string());
    };
    let mut batch = Batch::default();
    for feature in locations {
        match overland_fix(feature) {
            Some(fix) => batch.fixes.push(fix),
            None => batch.messages.push(Message {
                kind: ["type", "action"]
                    .iter()
                    .find_map(|key| feature.pointer(&format!("/properties/{key}")).and_then(Value::as_str))
                    .unwrap_or("feature")
                    .to_string(),
                payload: feature.clone(),
            }),
        }
    }
    // Policy: `current`, where Overland is as it has more queued than a batch holds, is a fix that comes again in a
    // later batch; `trip`, the trip it's on, comes again as it ends, as a location of its own.
    if let Some(fix) = payload.get("current").and_then(overland_fix) {
        batch.fixes.push(fix);
    }
    Ok(batch)
}
