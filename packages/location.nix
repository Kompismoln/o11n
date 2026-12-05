{
  clippy,
  lib,
  postgresql,
  postgresqlTestHook,
  rustPlatform,
}:
rustPlatform.buildRustPackage {
  pname = "location";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../crates/location;
    fileset = lib.fileset.unions [
      ../crates/location/Cargo.toml
      ../crates/location/Cargo.lock
      ../crates/location/src
    ];
  };
  cargoLock.lockFile = ../crates/location/Cargo.lock;

  nativeCheckInputs = [
    clippy
    (postgresql.withPackages (ps: [ ps.postgis ]))
    postgresqlTestHook
  ];
  preCheck = ''
    cargo clippy --offline --all-targets -- --deny warnings
  '';
  # Dependency: crates/location/src/tests.rs reads the database from LOCATION_TEST_DATABASE.
  postgresqlTestSetupSQL = ''
    CREATE ROLE test_user LOGIN;
    CREATE DATABASE test_db OWNER test_user;
    \connect test_db
    CREATE EXTENSION postgis;
  '';
  postgresqlTestSetupPost = ''
    export LOCATION_TEST_DATABASE="host=$PGHOST user=$PGUSER dbname=$PGDATABASE"
  '';

  meta.mainProgram = "location";
}
