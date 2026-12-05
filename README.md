<p align="center">
  <img src="docs/testlag-screenshot.png" alt="TestLag application with a sample incoming UDP rule matching a CIDR subnet" width="1060">
</p>

<h1 align="center">TestLag</h1>

<p align="center">
  <em>Add latency, jitter, packet loss and bandwidth limits to specific network
  flows on Linux — from a GUI or a CLI.</em>
</p>

## About

TestLag is a front-end over `tc`/netem for testing software on a bad network
without degrading your whole machine. You define rules — *this interface, this
flow, 300 ms of latency, 5 % loss* — and start and stop them individually.
Traffic that does not match a rule is untouched, so one API endpoint can crawl
while SSH stays fast.

## Features

- Latency, jitter, packet loss and bandwidth limits, per rule
- Match flows by direction, protocol, source/destination IP (or CIDR) and port
- Any number of rules per interface, started and stopped independently
- GTK3 GUI and a headless CLI over the same profile and the same `tc` state
- A GTK-free `testlag-cli` build and a distroless Docker image for CI
- Live view of the qdisc and filter tree
- Rules persist as JSON in `~/.config/testlag/profile.json`

## Install

Install the build and runtime dependencies:

```sh
# Fedora / RHEL
sudo dnf install gcc make pkgconf-pkg-config gtk3-devel glib2-devel iproute iproute-tc

# Debian / Ubuntu
sudo apt install build-essential pkg-config libgtk-3-dev libglib2.0-dev iproute2

# Arch
sudo pacman -S --needed base-devel pkgconf gtk3 glib2 iproute2
```

Then build:

```sh
git clone <this repository>
cd testlag
make                # builds ./testlag
```

For servers, containers and CI there is a headless build that needs only GLib
(`libglib2.0-dev` / `glib2-devel`) and iproute2, without GTK:

```sh
make testlag-cli    # same CLI commands, no GUI
```

There is no install step. To put it on your `PATH`:

```sh
sudo install -m 0755 testlag /usr/local/bin/testlag
```

Other targets: `make test`, `make test-run`, `make test-cli`, `make docker-test`,
`make clean`.

## Quick start

```sh
# 300 ms of latency on everything leaving eth0
sudo ./testlag add --iface eth0 --latency 300 --active

sudo ./testlag list                 # see the rule and its state
sudo ./testlag status               # see the qdisc tree it built
sudo ./testlag stop all             # put the interface back
```

Or run `./testlag` with no arguments for the GUI: pick an interface, fill in
the effects, **Add**, then **Start**.

## Run

```sh
./testlag                          # GUI; opens a password dialog when needed
sudo ./testlag                     # run the whole app as root
./testlag --profile /path/p.json   # custom profile file
```

CLI commands:

```sh
testlag run --iface IFACE [rule opts] # foreground scenario; no profile
testlag reset --iface IFACE  # remove leftover TestLag shaping; no profile
testlag list                 # list rules (index, iface, match, effects, state)
testlag ifaces               # list available network interfaces
testlag add --iface IFACE [rule opts]
testlag edit N [rule opts]   # update rule N
testlag del N                # delete rule N
testlag start N | all        # apply rule(s) via tc
testlag stop  N | all        # remove rule(s) from tc
testlag status               # show live tc state
testlag help                 # show full option list
```

For a standalone scenario without loading or saving a profile:

```sh
sudo ./testlag run --iface eth0 --latency 300
sudo ./testlag run --iface eth0 --protocol tcp --dst-port 443 --latency 150 --jitter 30
```

`run` stays in the foreground and removes its traffic shaping when it receives
Ctrl+C (SIGINT), SIGTERM (ordinary `kill`), or SIGHUP. It accepts the same rule
options as `add`, except `--active`: the scenario starts immediately. The
interface must have no existing TestLag rules, custom root qdisc, or ingress
setup; stop those rules before running a standalone scenario. Other interfaces
can continue running profile rules. Avoid changing rules on the standalone
interface from another process while `run` is active.

SIGKILL (`kill -9`), a crash, or power loss cannot trigger process cleanup.
After SIGKILL or a crash, remove leftover shaping before reusing the interface:

```sh
sudo ./testlag reset --iface eth0
```

`reset` removes TestLag's root `htb` tree and its own ingress/IFB setup from
the interface, and does nothing on an interface that is not shaped.

Rule options for `add`/`edit`/`run`:

```
--iface IFACE       interface (required for add; e.g. lo, eth0)
--direction DIR     outgoing (default), incoming, or both
--protocol PROTO    any (default), tcp, udp, sctp, icmp, icmpv6
--src-ip IP         source IP or CIDR (default: any)
--src-port PORT     source port (default: any)
--dst-ip IP         destination IP or CIDR (default: any)
--dst-port PORT     destination port (default: any)
--latency MS        latency in milliseconds, 0-60000
--jitter MS         jitter in milliseconds, 0-60000
--drop PCT          packet loss percent, 0-100
--bandwidth RATE    rate limit, e.g. 100kbit, 1mbit
--active            (add only) start the rule immediately
```

Rules shape **outgoing** traffic by default, so "lag everyone using my web
server" matches the replies it sends (`--src-port 80`). Use
`--direction incoming` for the other side. If a rule seems to do nothing,
check `ip route get <ip>` — `local ... dev lo` means the traffic never leaves
the machine, and the rule belongs on `lo`.

Use `--direction both` to delay an outgoing flow and its incoming reverse flow:

```sh
sudo ./testlag run --iface eth0 --direction both --dst-ip 192.168.1.1 --latency 100
```

This adds 100 ms to packets sent to `192.168.1.1` and 100 ms to packets
received from it (roughly 200 ms extra round-trip latency). For `both`, specify
source/destination IPs and ports as they appear on outgoing packets; TestLag
swaps source and destination for the incoming match. Protocol and effects apply
to both directions. The same option works with `add`/`edit` and profiles, and
**Both** is available in the GUI. Without endpoint filters, it affects all
traffic in both directions. Explicit `incoming` rules retain their usual
packet source/destination semantics.

Closing the GUI stops every active rule before quitting; the rules stay in the
profile and can be started again next launch.

## Docker and CI

The image contains only `testlag-cli`, `tc` and `ip`, on
[distroless](https://github.com/GoogleContainerTools/distroless) `cc-debian13`.
It has no shell, and it is about 13 MB compressed.

```sh
docker pull ghcr.io/chainfirelabs/testlag:latest   # published by GitHub Actions
# or build it yourself:
docker build -t testlag .
make docker-test IMAGE=testlag   # end-to-end check: measures real RTTs
```

Images for amd64 and arm64 are published by `.github/workflows/docker.yml`:
`:latest` and `:main` from the main branch, and `:1.2.3` and `:1.2` from a
`1.2.3` tag. `.gitlab-ci.yml` publishes the same image to the GitLab registry.

Shaping needs `--cap-add NET_ADMIN` (not `--privileged`), and it applies to
whatever network namespace the container joins:

| Run with | Shapes | After SIGKILL |
|---|---|---|
| `--network container:<name>` (sidecar) | that container's traffic only | gone with the target container |
| `--network host` | the CI host's real interface | stays: run `reset` |
| default bridge | only the testlag container itself | gone with it |

The sidecar is the usual choice. Start it detached, wait for the readiness
line, run your tests, and stop it. `docker stop` sends SIGTERM, which removes
the shaping (exit code 143):

```sh
docker run -d --name lag --cap-add NET_ADMIN --network container:app \
    testlag run --iface eth0 --direction both --dst-ip 10.0.0.5 --latency 100

until docker logs lag 2>&1 | grep -q '^Running standalone'; do
    docker inspect -f '{{.State.Running}}' lag | grep -q true || { docker logs lag; exit 1; }
    sleep 0.2
done

./run-my-tests.sh
docker stop lag
```

In GitHub Actions, a `services:` container can be shaped in the same way with
`--network container:${{ job.services.<name>.id }}`. In GitLab CI, use
Docker-in-Docker; see `.gitlab-ci.yml`.

Requirements and limits:

- The host kernel must provide `sch_htb`, `sch_netem`, `cls_flower`,
  `sch_ingress`, `act_mirred` and `ifb`. A container cannot load modules
  itself, but the kernel normally loads them on demand.
- Kubernetes-based runners usually need `NET_ADMIN` added to the pod's
  `securityContext`. Sandboxed runtimes such as gVisor may not support netem.
- Interfaces with a kernel-default root qdisc (`noqueue`, `fq_codel`, `mq`,
  `pfifo_fast`, `fq`) are taken over and restored on stop. TestLag refuses any
  other root qdisc.
- Use `--network host` only if your runner allows it. Use `reset` when a job
  is cancelled with SIGKILL.

## License

[MIT](LICENSE) © 2026 ChainFire Labs.
