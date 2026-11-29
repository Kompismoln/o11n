# nixos/services/nix-remote-build.py
#
# Usage: nix-remote-build serve | work
#
# serve runs once per connection, with the connection as stdin and stdout: an HTTP request from
# nginx, POST /nix-build/[?run=<n>&from=<bytes>] with a derivation's name in the store on each line
# of its body. Without run it starts a build of the derivations' outputs, or, while one of the same
# derivations runs, attaches to it; with run, it attaches to that run of them from that byte of its
# log. It streams the log, a line "nix-remote-build: run <n>" first and "nix-remote-build: running"
# every HEARTBEAT seconds the log is silent, and last "nix-remote-build: exit <status>".
#
# work runs the builds, in a unit no connection belongs to, so that a client that leaves leaves
# its build running. A run its last start interrupted ends with exit 1.
import fcntl
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.parse

STATE = os.environ.get("STATE_DIRECTORY", "/var/lib/nix-remote-builds")
STORE = os.environ.get("NIX_STORE_DIR", "/nix/store")
HEARTBEAT = float(os.environ.get("HEARTBEAT", "30"))
KEEP = float(os.environ.get("KEEP_DAYS", "7")) * 86400
PREFIX = "nix-remote-build: "

DRV = re.compile(r"[0-9a-z]{32}-[A-Za-z0-9+._?=-]+\.drv")


class Job:
    def __init__(self, drvs):
        self.drvs = sorted(set(drvs))
        name = hashlib.sha256("\n".join(self.drvs).encode()).hexdigest()[:32]
        self.dir = os.path.join(STATE, name)

    @classmethod
    def at(cls, directory):
        job = cls.__new__(cls)
        job.dir = directory
        with open(job.path("drvs")) as drvs:
            job.drvs = drvs.read().split()
        return job

    def path(self, name):
        return os.path.join(self.dir, name)

    def lock(self):
        os.makedirs(self.dir, exist_ok=True)
        lock = open(self.path("lock"), "w")
        fcntl.flock(lock, fcntl.LOCK_EX)
        return lock

    def read(self, name):
        try:
            with open(self.path(name)) as file:
                return file.read().strip()
        except FileNotFoundError:
            return None

    def write(self, name, value):
        with open(self.path(name) + ".new", "w") as file:
            file.write(f"{value}\n")
        os.replace(self.path(name) + ".new", self.path(name))

    def run(self):
        return int(self.read("run") or 0)

    def pending(self):
        pending = self.read("pending")
        return None if pending is None else int(pending)

    def status(self, run):
        return self.read(f"{run}.status")


def respond(status, body=None):
    sys.stdout.buffer.write(
        f"HTTP/1.1 {status}\r\nContent-Type: text/plain; charset=utf-8\r\nConnection: close\r\n\r\n".encode()
    )
    if body is not None:
        sys.stdout.buffer.write(f"{body}\n".encode())
    sys.stdout.buffer.flush()


def request():
    line = sys.stdin.buffer.readline().decode(errors="replace").split()
    length = 0
    while header := sys.stdin.buffer.readline().strip():
        name, _, value = header.decode(errors="replace").partition(":")
        if name.strip().lower() == "content-length" and value.strip().isdigit():
            length = int(value)
    if len(line) < 2 or line[0] != "POST" or length > 1 << 20:
        return None
    url = urllib.parse.urlsplit(line[1])
    drvs = sys.stdin.buffer.read(length).decode(errors="replace").split()
    if url.path != "/nix-build/" or not drvs or not all(DRV.fullmatch(drv) for drv in drvs):
        return None
    query = urllib.parse.parse_qs(url.query)
    try:
        run = int(query["run"][0]) if "run" in query else None
        offset = int(query.get("from", ["0"])[0])
    except ValueError:
        return None
    return drvs, run, offset


def serve():
    asked = request()
    if asked is None:
        respond("400 Bad Request", "usage: POST /nix-build/[?run=<n>&from=<bytes>], a derivation's name on each line")
        return
    drvs, run, offset = asked
    missing = [drv for drv in drvs if not os.path.exists(os.path.join(STORE, drv))]
    if missing:
        respond("404 Not Found", f"not in the store, to be copied there first: {' '.join(missing)}")
        return

    job = Job(drvs)
    with job.lock():
        current, pending = job.run(), job.pending()
        if run is None:
            # Policy: a request for derivations that are building attaches to them, so that one started twice builds once.
            if pending is not None:
                run = pending
            elif current > 0 and job.status(current) is None:
                run = current
            else:
                run = current + 1
                job.write("drvs", "\n".join(job.drvs))
                job.write("pending", run)
        elif run != current and run != pending:
            respond("410 Gone", f"run {run} of these derivations is gone, and the builder's last is {current}")
            return

    respond("200 OK")
    out = sys.stdout.buffer
    try:
        say(out, f"run {run}")
        waited = 0.0
        while job.run() < run:
            time.sleep(0.2)
            waited += 0.2
            if waited >= HEARTBEAT:
                say(out, "running")
                waited = 0.0
        follow(job, run, offset, out)
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())


def say(out, what):
    out.write(f"{PREFIX}{what}\n".encode())
    out.flush()


# Policy: the log is sent in whole lines, so that the lines nix-remote-build says go between them, and a client's
# count of the log's bytes is where it attaches again.
def follow(job, run, offset, out):
    with open(job.path(f"{run}.log"), "rb") as log:
        log.seek(offset)
        pending = b""
        silent = 0.0
        while True:
            chunk = log.read(65536)
            if chunk:
                pending += chunk
                lines, newline, pending = pending.rpartition(b"\n")
                if newline:
                    out.write(lines + newline)
                    out.flush()
                    silent = 0.0
                continue
            status = job.status(run)
            if status is not None:
                pending += log.read()
                if pending:
                    out.write(pending if pending.endswith(b"\n") else pending + b"\n")
                say(out, f"exit {status}")
                return
            time.sleep(0.2)
            silent += 0.2
            if silent >= HEARTBEAT:
                say(out, "running")
                silent = 0.0


def jobs():
    for name in os.listdir(STATE):
        directory = os.path.join(STATE, name)
        if os.path.isfile(os.path.join(directory, "drvs")):
            yield Job.at(directory)


def start(job):
    with job.lock():
        run = job.pending()
        for name in os.listdir(job.dir):
            if re.fullmatch(r"[0-9]+\.(log|status)", name) and int(name.split(".")[0]) < run - 1:
                os.remove(job.path(name))
        with open(job.path(f"{run}.log"), "ab") as log:
            build = subprocess.Popen(
                ["nix", "--extra-experimental-features", "nix-command", "build", "--no-link", "-L", "--keep-going"] + [f"{STORE}/{drv}^*" for drv in job.drvs],
                stdin=subprocess.DEVNULL,
                stdout=log,
                stderr=subprocess.STDOUT,
            )
        job.write("run", run)
        os.remove(job.path("pending"))
    return run, build


def finish(job, run, status):
    with job.lock():
        job.write(f"{run}.status", status)


def prune(now):
    for job in jobs():
        run = job.run()
        try:
            finished = os.path.getmtime(job.path(f"{run}.status"))
        except FileNotFoundError:
            continue
        if job.pending() is None and now - finished > KEEP:
            shutil.rmtree(job.dir, ignore_errors=True)


def work():
    for job in jobs():
        run = job.run()
        if run > 0 and job.status(run) is None:
            with open(job.path(f"{run}.log"), "ab") as log:
                log.write(f"{PREFIX}the builder restarted, which stopped run {run}\n".encode())
            finish(job, run, 1)
    running = {}
    pruned = 0.0
    while True:
        for job in jobs():
            if job.dir not in running and job.pending() is not None:
                running[job.dir] = (job, *start(job))
        for directory, (job, run, build) in list(running.items()):
            status = build.poll()
            if status is not None:
                finish(job, run, status)
                del running[directory]
        now = time.time()
        if now - pruned > 3600:
            prune(now)
            pruned = now
        time.sleep(1)


if __name__ == "__main__":
    {"serve": serve, "work": work}[sys.argv[1]]()
