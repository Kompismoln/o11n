use crate::ingest::{Batch, Format};
use postgres::Client;
use postgres::types::ToSql;
use serde_json::{Map, Value, json};

// Policy: a fix that comes again, as an app sends what it isn't sure arrived, is kept once, as is a message.
// Dependency: nixos/apps/location.nix makes the postgis extension, which only a superuser can.
pub const SCHEMA: &str = "
create table if not exists fix (
  id bigint generated always as identity primary key,
  username text not null,
  device text not null,
  format text not null,
  time timestamptz not null,
  lat double precision not null check (lat between -90 and 90),
  lon double precision not null check (lon between -180 and 180),
  position geography(Point, 4326) generated always as (st_setsrid(st_makepoint(lon, lat), 4326)::geography) stored,
  accuracy double precision,
  altitude double precision,
  vertical_accuracy double precision,
  speed double precision,
  course double precision,
  battery double precision,
  payload jsonb not null,
  received timestamptz not null default now(),
  unique (username, device, time, lat, lon)
);
create index if not exists fix_time on fix (username, time, id);
create index if not exists fix_position on fix using gist (position);

create table if not exists message (
  id bigint generated always as identity primary key,
  username text not null,
  device text not null,
  format text not null,
  kind text not null,
  payload jsonb not null,
  received timestamptz not null default now()
);
create unique index if not exists message_once on message (username, device, md5(payload::text));
";

pub fn store(db: &mut Client, user: &str, device: &str, format: Format, batch: &Batch) -> Result<(), postgres::Error> {
    let mut transaction = db.transaction()?;
    let fix = transaction.prepare(
        "insert into fix (username, device, format, time, lat, lon, accuracy, altitude, vertical_accuracy, speed, course, battery, payload)
         values ($1, $2, $3, to_timestamp($4), $5, $6, $7, $8, $9, $10, $11, $12, $13)
         on conflict do nothing",
    )?;
    for each in &batch.fixes {
        transaction.execute(
            &fix,
            &[
                &user,
                &device,
                &format.name(),
                &each.time,
                &each.lat,
                &each.lon,
                &each.accuracy,
                &each.altitude,
                &each.vertical_accuracy,
                &each.speed,
                &each.course,
                &each.battery,
                &each.payload,
            ],
        )?;
    }
    let message = transaction.prepare(
        "insert into message (username, device, format, kind, payload) values ($1, $2, $3, $4, $5)
         on conflict do nothing",
    )?;
    for each in &batch.messages {
        transaction.execute(&message, &[&user, &device, &format.name(), &each.kind, &each.payload])?;
    }
    transaction.commit()
}

pub struct Query {
    pub from: Option<f64>,
    pub to: Option<f64>,
    pub device: Option<String>,
    pub bbox: Option<[f64; 4]>,
    pub after: Option<(i64, i64)>,
    pub limit: i64,
    pub payload: bool,
}

const COLUMNS: &str = "id, device, format,
  to_char(time at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') as time,
  (extract(epoch from time) * 1000000)::bigint as micros,
  lat, lon, accuracy, altitude, vertical_accuracy, speed, course, battery";

fn feature(row: &postgres::Row, payload: bool) -> Value {
    let mut properties = Map::new();
    properties.insert("time".to_string(), json!(row.get::<_, String>("time")));
    properties.insert("device".to_string(), json!(row.get::<_, String>("device")));
    properties.insert("format".to_string(), json!(row.get::<_, String>("format")));
    for name in [
        "accuracy",
        "altitude",
        "vertical_accuracy",
        "speed",
        "course",
        "battery",
    ] {
        if let Some(value) = row.get::<_, Option<f64>>(name) {
            properties.insert(name.to_string(), json!(value));
        }
    }
    if payload {
        properties.insert("payload".to_string(), row.get::<_, Value>("payload"));
    }
    json!({
        "type": "Feature",
        "id": row.get::<_, i64>("id"),
        "geometry": { "type": "Point", "coordinates": [row.get::<_, f64>("lon"), row.get::<_, f64>("lat")] },
        "properties": properties,
    })
}

pub fn fixes(db: &mut Client, user: &str, query: &Query) -> Result<Value, postgres::Error> {
    let [west, south, east, north] = query.bbox.map_or([None; 4], |bbox| bbox.map(Some));
    let (after_micros, after_id) = query.after.unzip();
    let sql = format!(
        "select {COLUMNS}{} from fix
         where username = $1
           and ($2::float8 is null or time >= to_timestamp($2))
           and ($3::float8 is null or time < to_timestamp($3))
           and ($4::text is null or device = $4)
           and ($5::float8 is null or position && st_makeenvelope($5, $6, $7, $8, 4326)::geography)
           and ($9::int8 is null or (time, id) > ('epoch'::timestamptz + $9 * interval '1 microsecond', $10::int8))
         order by time, id
         limit $11",
        if query.payload { ", payload" } else { "" }
    );
    let params: [&(dyn ToSql + Sync); 11] = [
        &user,
        &query.from,
        &query.to,
        &query.device,
        &west,
        &south,
        &east,
        &north,
        &after_micros,
        &after_id,
        &(query.limit + 1),
    ];
    let rows = db.query(&sql, &params)?;
    let more = rows.len() as u64 > query.limit.unsigned_abs();
    let rows = &rows[..rows.len().min(usize::try_from(query.limit).unwrap_or(usize::MAX))];
    let next = more.then(|| {
        let last = rows.last().expect("a fix before the ones after it");
        format!("{}.{}", last.get::<_, i64>("micros"), last.get::<_, i64>("id"))
    });
    Ok(json!({
        "type": "FeatureCollection",
        "features": rows.iter().map(|row| feature(row, query.payload)).collect::<Vec<_>>(),
        "next": next,
    }))
}

pub fn last(db: &mut Client, user: &str) -> Result<Value, postgres::Error> {
    let rows = db.query(
        &format!(
            "select distinct on (device) {COLUMNS} from fix where username = $1 order by device, time desc, id desc"
        ),
        &[&user],
    )?;
    Ok(json!({
        "type": "FeatureCollection",
        "features": rows.iter().map(|row| feature(row, false)).collect::<Vec<_>>(),
    }))
}

pub fn devices(db: &mut Client, user: &str) -> Result<Value, postgres::Error> {
    let rows = db.query(
        "select device, count(*) as fixes,
           to_char(min(time) at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') as first,
           to_char(max(time) at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') as last
         from fix where username = $1 group by device order by device",
        &[&user],
    )?;
    Ok(Value::Array(
        rows.iter()
            .map(|row| {
                json!({
                    "device": row.get::<_, String>("device"),
                    "fixes": row.get::<_, i64>("fixes"),
                    "first": row.get::<_, String>("first"),
                    "last": row.get::<_, String>("last"),
                })
            })
            .collect(),
    ))
}
