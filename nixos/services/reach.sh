#!/usr/bin/env bash
# Probe: whether the host reaches each host on each network its routes name, and the internet on IPv4 and IPv6, a line
# each: target, network, ok or fail, then the latency in ms or why, and with `speed` the Mbit/s up and down, `-` where
# it has none.
set -uo pipefail

case ${1:-} in
latency) speed=0 ;;
speed) speed=1 ;;
*)
	echo "reach: the argument is latency or speed, not '${1:-}'" >&2
	exit 2
	;;
esac

# Dependency: nixos/services/reach.nix sets TARGETS, a line per network of each host: its name, the network's, its
# address there and whether it serves iperf3, and PING, INTERNET, DOWNLOAD and IPERF_PORT.
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

ping_target() {
	local address=$1 said loss
	said=$("$PING" -n -q -c 3 -i 0.2 -W 2 "$address" 2>&1)
	loss=$(sed -nE 's/.* ([0-9.]+)% packet loss.*/\1/p' <<<"$said")
	if [[ -n $loss && $loss != 100 ]]; then
		printf 'ok\t%s\n' "$(sed -nE 's|^rtt [^=]+= [0-9.]+/([0-9.]+)/.*|\1|p' <<<"$said")"
	elif [[ -n $loss ]]; then
		printf 'fail\tno answer from %s\n' "$address"
	else
		printf 'fail\t%s\n' "$(head -n 1 <<<"$said")"
	fi
}

mbits() { awk -v bits="$1" 'BEGIN { printf "%.0f", bits / 1000000 }'; }

# Fact: an iperf3 server runs one test at a time, and refuses another meanwhile, as another host's probe.
iperf() {
	local tries said
	for tries in 1 2 3 4 5; do
		if said=$(iperf3 -c "$1" -p "$IPERF_PORT" -t 3 -J "${@:2}" 2>&1); then
			jq -r '.end.sum_received.bits_per_second' <<<"$said"
			return
		fi
		jq -e '.error | test("busy")' <<<"$said" >/dev/null 2>&1 || break
		sleep $((tries * 2))
	done
	echo "-"
}

index=0
while read -r name network address serves; do
	[[ -n $name ]] || continue
	index=$((index + 1))
	# Policy: every network is pinged at once, and measured after, one at a time, so that tests don't share a link.
	printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$network" "$address" "$serves" "$(ping_target "$address")" \
		>"$temp/$(printf '%04d' "$index")" &
done <"$TARGETS"

internet() {
	local family=$1 said
	if said=$(curl -"$family" -sS -o /dev/null --max-time 10 -w '%{time_total}' "$INTERNET" 2>"$temp/curl$family"); then
		printf 'ok\t%s' "$(awk -v t="$said" 'BEGIN { printf "%.1f", t * 1000 }')"
	else
		printf 'fail\t%s' "$(head -n 1 "$temp/curl$family")"
	fi
}
for family in 4 6; do
	printf 'internet\tipv%s\t%s\n' "$family" "$(internet "$family")" >"$temp/internet$family" &
done
wait

for file in "$temp"/[0-9]*; do
	[[ -e $file ]] || continue
	IFS=$'\t' read -r name network address serves state detail <"$file"
	line=$name$'\t'$network$'\t'$state$'\t'$detail
	if ((speed)); then
		if [[ $state == ok && $serves == 1 ]]; then
			up=$(iperf "$address")
			down=$(iperf "$address" -R)
			[[ $up == - ]] || up=$(mbits "$up")
			[[ $down == - ]] || down=$(mbits "$down")
			line+=$'\t'"$up"$'\t'"$down"
		fi
	fi
	echo "$line"
done

for family in 4 6; do
	line=$(<"$temp/internet$family")
	if ((speed)) && [[ $line == *$'\tok\t'* ]]; then
		down=$(curl -"$family" -sS -o /dev/null --max-time 30 -r 0-104857599 -w '%{speed_download}' "$DOWNLOAD" 2>/dev/null) &&
			line+=$'\t-\t'"$(mbits "$(awk -v b="$down" 'BEGIN { print b * 8 }')")"
	fi
	echo "$line"
done
