#!/usr/bin/env bash
# End-to-end check of the container image in the sidecar pattern:
#   target container  <-- ping -->  peer container
#   testlag sidecar joins the target's network namespace and shapes eth0.
#
# Usage: IMAGE=testlag:latest ./test/test_docker.sh   (or: make docker-test)
set -euo pipefail

DOCKER=${DOCKER:-docker}
IMAGE=${IMAGE:-testlag:latest}
HELPER=${HELPER_IMAGE:-busybox:stable}
id=testlag-e2e-$$
net=$id-net

cleanup() {
    $DOCKER rm -f "$id-lag" "$id-target" "$id-peer" >/dev/null 2>&1 || true
    $DOCKER network rm "$net" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Average RTT in ms of 5 pings from target to peer.
rtt() {
    $DOCKER exec "$id-target" ping -c 5 -i 0.2 -q "$peer_ip" |
        awk -F'[/ ]+' '/min\/avg\/max/ { printf "%d\n", $(NF-2) }'
}

qdisc() {
    $DOCKER run --rm --network "container:$id-target" --entrypoint /usr/sbin/tc \
        "$IMAGE" qdisc show dev eth0
}

# Start a detached sidecar and wait until it reports the shaping is applied.
start_lag() {
    $DOCKER run -d --name "$id-lag" --cap-add NET_ADMIN \
        --network "container:$id-target" "$IMAGE" "$@" >/dev/null
    for _ in $(seq 50); do
        $DOCKER logs "$id-lag" 2>&1 | grep -q '^Running standalone' && return 0
        [ "$($DOCKER inspect -f '{{.State.Running}}' "$id-lag")" = true ] ||
            { $DOCKER logs "$id-lag" >&2; fail "sidecar exited during startup"; }
        sleep 0.2
    done
    fail "sidecar did not become ready"
}

echo "== image basics"
$DOCKER run --rm "$IMAGE" help | grep -q '^Usage: testlag' || fail "help"
$DOCKER run --rm "$IMAGE" ifaces | grep -qx eth0 || fail "ifaces does not list eth0"
$DOCKER run --rm "$IMAGE" run --iface eth0 --latency 10 >/dev/null 2>&1 &&
    fail "run without NET_ADMIN should fail"

echo "== containers"
$DOCKER network create "$net" >/dev/null
$DOCKER run -d --name "$id-peer" --network "$net" "$HELPER" sleep 600 >/dev/null
$DOCKER run -d --name "$id-target" --network "$net" "$HELPER" sleep 600 >/dev/null
peer_ip=$($DOCKER inspect -f "{{(index .NetworkSettings.Networks \"$net\").IPAddress}}" "$id-peer")
base=$(rtt); echo "baseline rtt ${base} ms"
[ "$base" -lt 50 ] || fail "baseline rtt too high: $base"

echo "== sidecar: 100 ms each way to the peer, stopped with docker stop"
start_lag run --iface eth0 --direction both --dst-ip "$peer_ip" --latency 100
shaped=$(rtt); echo "shaped rtt ${shaped} ms"
[ "$shaped" -ge 190 ] || fail "expected >= 190 ms with shaping, got $shaped"
$DOCKER stop "$id-lag" >/dev/null
code=$($DOCKER inspect -f '{{.State.ExitCode}}' "$id-lag")
[ "$code" = 143 ] || fail "expected exit 143 after SIGTERM, got $code"
qdisc | grep -q htb && fail "shaping left behind after docker stop"
[ "$(rtt)" -lt 50 ] || fail "rtt did not recover after docker stop"
$DOCKER rm "$id-lag" >/dev/null

echo "== SIGKILL leaves shaping; reset removes it"
start_lag run --iface eth0 --latency 100
$DOCKER kill "$id-lag" >/dev/null
qdisc | grep -q htb || fail "expected leftover shaping after SIGKILL"
$DOCKER rm "$id-lag" >/dev/null
$DOCKER run --rm --cap-add NET_ADMIN --network "container:$id-target" \
    "$IMAGE" reset --iface eth0 | grep -q 'Removed' || fail "reset"
qdisc | grep -q htb && fail "reset left shaping behind"
[ "$(rtt)" -lt 50 ] || fail "rtt did not recover after reset"

echo "Docker image end-to-end checks passed"
