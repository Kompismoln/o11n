use crate::Error;
use crate::acting::Acting;
use crate::status::State;
use crate::store::Org;
use crate::util::{self, run};

pub struct Told {
    pub key: String,
    pub state: State,
    pub why: String,
}

impl Told {
    pub fn line(&self) -> String {
        if self.why.is_empty() {
            format!("{} {}", self.key, self.state.word())
        } else {
            format!("{} {}: {}", self.key, self.state.word(), self.why.replace('\n', "\n  "))
        }
    }
}

// Dependency: nixos/services/reach.sh says a line a target: its name, the network, ok or fail, the latency in ms or why,
// and with speed the Mbit/s up and down, each `-` where it has none.
fn line(host: &str, said: &str, unreachable_at_times: impl Fn(&str) -> bool) -> Option<Told> {
    let fields: Vec<&str> = said.split('\t').collect();
    let [target, network, state, detail, rest @ ..] = fields.as_slice() else {
        return None;
    };
    let speeds = match rest {
        [up, down, ..] => {
            let speed = |mbits: &str| {
                if mbits == "-" {
                    "?".to_owned()
                } else {
                    format!("{mbits} Mbit/s")
                }
            };
            if *up == "-" {
                format!(", {} down", speed(down))
            } else {
                format!(", {} up, {} down", speed(up), speed(down))
            }
        }
        _ => String::new(),
    };
    let (state, why) = match *state {
        "ok" => (State::Ok, format!("{detail} ms{speeds}")),
        // Policy: a host without an endpoint, as a workstation, is expected to be out of reach at times.
        _ if *target != "internet" && unreachable_at_times(&format!("host-{target}")) => {
            (State::Skip, format!("{detail}, and {target} has no endpoint"))
        }
        _ => (State::Fail, (*detail).to_owned()),
    };
    Some(Told {
        key: format!("{host} reach {target} {network}"),
        state,
        why,
    })
}

impl Org {
    pub fn reaching(&self, ids: &[String]) -> Vec<String> {
        ids.iter()
            .filter(|id| {
                self.entity(id).is_ok_and(|entity| {
                    entity.class == "host" && entity.services.iter().any(|service| service == "reach")
                })
            })
            .cloned()
            .collect()
    }

    // Dependency: nixos/services/reach.nix runs the probe for the reach service's ssh-key, with latency or speed as its
    // argument, and nothing else.
    pub fn probe(&self, id: &str, acting: &Acting, speed: bool) -> Result<String, Error> {
        let user = &self.entity("service-reach")?.name;
        let mut ssh = self.pinned_ssh(id, user, acting.command("ssh"))?;
        run(ssh.command.arg(if speed { "speed" } else { "latency" }), None)
    }

    pub fn told(&self, id: &str, said: Result<String, Error>) -> Vec<Told> {
        match said {
            Ok(said) => said
                .lines()
                .filter_map(|said| {
                    line(id, said, |id| {
                        self.entity(id).is_ok_and(|entity| entity.endpoint.is_none())
                    })
                })
                .collect(),
            Err(error) => {
                let why = error.to_string();
                let (state, why) = if self.entity(id).is_ok_and(|entity| entity.endpoint.is_none()) {
                    (State::Skip, format!("{why}, and it has no endpoint"))
                } else {
                    (State::Fail, why)
                };
                vec![Told {
                    key: format!("{id} reach"),
                    state,
                    why,
                }]
            }
        }
    }

    pub fn reach(&self, groups: &[String], speed: bool, failed_only: bool) -> Result<(), Error> {
        let ids = self.reaching(&self.export.expand(groups.iter().map(String::as_str))?);
        if ids.is_empty() {
            return Err(Error::new(format!(
                "no host of {} has the reach service",
                groups.join(" ")
            )));
        }
        let acting = self.acting("service-reach")?;
        let probe = |id: &String| self.probe(id, &acting, speed);
        util::quiet();
        // Policy: without speed the hosts are probed side by side; with it one after another, as a host's iperf3
        // serves one test at a time and tests side by side share links.
        let said: Vec<Result<String, Error>> = if speed {
            ids.iter().map(probe).collect()
        } else {
            std::thread::scope(|scope| {
                let probing: Vec<_> = ids.iter().map(|id| scope.spawn(|| probe(id))).collect();
                probing
                    .into_iter()
                    .map(|probing| {
                        probing
                            .join()
                            .unwrap_or_else(|_| Err(Error::new("probing a host panicked")))
                    })
                    .collect()
            })
        };
        let (mut failed, mut total) = (0, 0);
        for (id, said) in ids.iter().zip(said) {
            for told in self.told(id, said) {
                total += 1;
                let fails = told.state == State::Fail;
                if fails {
                    failed += 1;
                }
                if fails || !failed_only {
                    println!("{}", told.line());
                }
            }
        }
        if failed > 0 {
            return Err(Error::new(format!("{failed} of {total} failed")));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn told(said: &str, endpoint: Option<&str>) -> Option<(bool, String)> {
        line("host-alice", said, |id| id == "host-bob" && endpoint.is_none())
            .map(|told| (told.state == State::Fail, told.line()))
    }

    #[test]
    fn a_line_says_the_latency_and_speeds_and_a_host_without_an_endpoint_out_of_reach_is_skipped() {
        assert_eq!(
            told("bob\twg0\tok\t0.8", None).unwrap().1,
            "host-alice reach bob wg0 ok: 0.8 ms"
        );
        assert_eq!(
            told("bob\twg0\tok\t0.8\t940\t-", None).unwrap().1,
            "host-alice reach bob wg0 ok: 0.8 ms, 940 Mbit/s up, ? down"
        );
        assert_eq!(
            told("internet\tipv4\tok\t12.0\t-\t380", None).unwrap().1,
            "host-alice reach internet ipv4 ok: 12.0 ms, 380 Mbit/s down"
        );
        assert_eq!(
            told("bob\twg0\tfail\tno answer from fd00::2", None),
            Some((
                false,
                "host-alice reach bob wg0 skip: no answer from fd00::2, and bob has no endpoint".to_owned()
            ))
        );
        assert_eq!(
            told("bob\twg0\tfail\tno answer from fd00::2", Some("bob.example.com")).map(|(fails, ..)| fails),
            Some(true)
        );
        assert_eq!(told("garbled", None), None);
    }
}
