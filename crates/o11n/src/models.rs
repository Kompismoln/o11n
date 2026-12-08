use std::collections::BTreeMap;
use std::fmt::Write;
use std::path::PathBuf;
use std::process::Command;

use sha2::{Digest, Sha256};

use crate::Error;
use crate::status::curl;
use crate::store::Org;
use crate::util::{TempDir, log, run};

// Fact: huggingface_hub reads HF_ENDPOINT and HF_TOKEN, and so does o11n, for the same Hub.
fn endpoint() -> String {
    std::env::var("HF_ENDPOINT")
        .ok()
        .filter(|endpoint| !endpoint.is_empty())
        .unwrap_or_else(|| "https://huggingface.co".to_owned())
        .trim_end_matches('/')
        .to_owned()
}

struct Hub {
    endpoint: String,
    headers: Option<PathBuf>,
    temp: TempDir,
}

impl Hub {
    fn new() -> Result<Self, Error> {
        let temp = TempDir::new()?;
        let headers = match std::env::var("HF_TOKEN") {
            Ok(token) if !token.is_empty() => Some(temp.file("headers", &format!("Authorization: Bearer {token}\n"))?),
            _ => None,
        };
        Ok(Self {
            endpoint: endpoint(),
            headers,
            temp,
        })
    }

    fn request(&self, path: &str) -> Command {
        let mut curl: Command = curl();
        // Fact: the Hub answers a file at a commit with a 307 to its resolve cache, whose body --fail-with-body takes
        // for the file.
        curl.args(["--fail-with-body", "--location"]);
        if let Some(headers) = &self.headers {
            curl.arg("-H").arg(format!("@{}", headers.display()));
        }
        curl.arg(format!("{}/{path}", self.endpoint));
        curl
    }

    fn get(&self, path: &str) -> Result<String, Error> {
        run(&mut self.request(path), None)
    }

    fn download(&self, path: &str) -> Result<Vec<u8>, Error> {
        let file = self.temp.path().join("download");
        run(self.request(path).arg("--output").arg(&file), None)?;
        std::fs::read(&file).map_err(|e| Error::new(format!("{}: {e}", file.display())))
    }

    // Fact: the Hub lists a commit's files, with the sha256 of each that Git LFS keeps, which the others' download
    // gives.
    fn files(&self, model: &str, commit: &str) -> Result<BTreeMap<String, String>, Error> {
        let answer = self.get(&format!("api/models/{model}/revision/{commit}?blobs=true"))?;
        let siblings = serde_json::from_str::<serde_json::Value>(&answer)
            .ok()
            .and_then(|value| value.get("siblings")?.as_array().cloned())
            .ok_or_else(|| Error::new(format!("the Hub lists no files of {model} at {commit}: {answer}")))?;
        let mut files = BTreeMap::new();
        for sibling in &siblings {
            let path = sibling
                .get("rfilename")
                .and_then(serde_json::Value::as_str)
                .ok_or_else(|| {
                    Error::new(format!(
                        "the Hub lists a file of {model} at {commit} without a name: {sibling}"
                    ))
                })?;
            let lfs = sibling
                .get("lfs")
                .and_then(|lfs| lfs.get("sha256")?.as_str())
                .map(str::to_ascii_lowercase);
            let sha256 = match lfs {
                Some(sha256) => sha256,
                None => Sha256::digest(self.download(&format!("{model}/resolve/{commit}/{path}"))?)
                    .iter()
                    .fold(String::new(), |mut hex, byte| {
                        let _ = write!(hex, "{byte:02x}");
                        hex
                    }),
            };
            files.insert(path.to_owned(), sha256);
        }
        Ok(files)
    }

    fn commit(&self, model: &str) -> Result<String, Error> {
        let answer = self.get(&format!("api/models/{model}/revision/main"))?;
        let sha = serde_json::from_str::<serde_json::Value>(&answer)
            .ok()
            .and_then(|value| value.get("sha")?.as_str().map(str::to_owned))
            .filter(|sha| sha.len() == 40 && sha.bytes().all(|byte| byte.is_ascii_hexdigit()))
            .ok_or_else(|| Error::new(format!("the Hub names no commit for {model}'s main: {answer}")))?;
        Ok(sha.to_ascii_lowercase())
    }
}

impl Org {
    // Dependency: org/services/vllm-library.nix reads an entry's revision, files and chat template from there.
    pub fn models(&self, entries: &[String]) -> Result<(), Error> {
        let library = &self.export.library;
        let mut models: Vec<&str> = Vec::new();
        for entry in entries {
            let model = library.get(entry).ok_or_else(|| {
                Error::new(format!(
                    "{entry} is no entry of service.vllm.library with a model from the Hub: name one of {}",
                    library.keys().cloned().collect::<Vec<_>>().join(", ")
                ))
            })?;
            models.push(model);
        }
        if entries.is_empty() {
            models.extend(library.values().map(String::as_str));
        }
        if models.is_empty() {
            return Err(Error::new("service.vllm.library has no model from the Hub"));
        }
        models.sort_unstable();
        models.dedup();
        let hub = Hub::new()?;
        for model in models {
            let commit = hub.commit(model)?;
            let template = hub
                .get(&format!("{model}/resolve/{commit}/chat_template.jinja"))
                .map_err(|e| Error::new(format!("{model} at {commit}: {e}")))?;
            let files = hub
                .files(model, commit.as_str())
                .map_err(|e| Error::new(format!("{model} at {commit}: {e}")))?;
            let files = serde_json::to_string_pretty(&files).map_err(|e| Error::new(e.to_string()))? + "\n";
            let details = format!("library/models--{}", model.replace('/', "--"));
            for (file, contents) in [
                ("refs/main", commit.as_str()),
                ("files.json", files.as_str()),
                ("chat_template.jinja", template.as_str()),
            ] {
                let relative = format!("{details}/{file}");
                self.write(&self.root.join(&relative), contents, false)?;
                self.stage(&relative)?;
            }
            log(format!("{model} at {commit}"));
        }
        Ok(())
    }
}
