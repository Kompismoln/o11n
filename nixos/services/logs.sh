#!/usr/bin/env bash
# Summary: what reached the host from outside since the span given, as counts and the most frequent sources.
set -uo pipefail

since=${1:-7d}
[[ $since =~ ^([1-9][0-9]*)([mhdw])$ ]] || {
	echo "logs: a span is a number and m, h, d or w, as 7d, not '$since'" >&2
	exit 2
}
declare -A units=([m]=minutes [h]=hours [d]=days [w]=weeks)
cutoff=$(date -d "-${BASH_REMATCH[1]} ${units[${BASH_REMATCH[2]}]}" +%Y-%m-%dT%H:%M:%S)
journal() { journalctl -q --since="${cutoff/T/ }" -o cat "$@" 2>/dev/null; }

norm() {
	sed -E 's/\b[0-9]{4}-[0-9]{2}-[0-9]{2}\b/D/g; s/\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) +[0-9]{1,2}\b/D/g;
		s/\b[0-9]{2}:[0-9]{2}:[0-9]{2}([.,][0-9]+)?\b/T/g;
		s/port [0-9]+/port N/g; s/\b([0-9]{1,3}\.){3}[0-9]{1,3}\b/IP/g; s/::ffff:IP\b/IP/g;
		s/(^|[^[:alnum:]._:])([0-9a-f]{1,4}(:[0-9a-f]{0,4}){2,7}|::[0-9a-f]{1,4}(:[0-9a-f]{1,4}){0,6})/\1IP/g; s/\]:[0-9]+/]:N/g;
		s/(^|[^[:alpha:]])(username|user|for)( |=<?)[^ ,<>]+/\1\2\3U/g; s/rip=[^ ,>]+/rip=IP/g; s/#[0-9]+/#N/g; s/thread-[0-9]+/thread-N/g;
		s/\b[0-9]+(\.[0-9]+)?(s|ms)\b/T/g; s/[0-9A-F]{10,}/Q/g; s/session=<[^>]*>/session=<S>/g; s/^<[0-9a-z]{6}>; //;
		s/^[0-9A-F]{6,}: /Q: /; s/^(imap|pop3|lmtp|managesieve)\([^)]*\)(<[^>]*>)*/\1(U)/; s/(from|to)=<[^>]*>/\1=<A>/g;
		s/delays=[^,]*/delays=N/; s/=[0-9]+(\.[0-9]+)?([,) ]|$)/=N\2/g; s/\b[0-9]+\.[0-9]+ secs\b/N secs/g'
}
own=" $(ip -o addr show 2>/dev/null | awk '{sub(/\/.*/, "", $4); printf "%s ", $4}')"
read -ra owns <<<"$own"
# Dependency: nixos/services/logs.nix sets ORG_PREFIX6 and ORG_PREFIX4 to the org's prefix and prefix4.
label() {
	awk -v f="$1" -v own="$own" -v p6="${ORG_PREFIX6:-}:" -v p4="${ORG_PREFIX4:-}." '
		NF < f { print; next }
		{
			rest = $0; out = ""
			for (i = 1; i <= f; i++) {
				match(rest, /^ *[^ ]+/)
				out = out substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1)
			}
			a = $f; gsub(/^\[|\]$/, "", a); sub(/^::ffff:/, "", a)
			tag = index(own, " " a " ") ? " (this host)" : \
				(length(p6) > 1 && index(a, p6) == 1) || (length(p4) > 1 && index(a, p4) == 1) ? " (org)" : ""
			print out tag rest
		}'
}
# Fact: keycloak writes an IPv6 address in full, as fd00:0:0:0:0:0:0:1, where ip, sshd and nginx write fd00::1.
compress() {
	awk '!/:/ { print; next }
		{
			a = tolower($0); n = 0
			if (i = index(a, "::")) {
				h = split(substr(a, 1, i - 1), head, ":"); t = split(substr(a, i + 2), tail, ":")
				for (j = 1; j <= h; j++) g[++n] = head[j]
				for (j = 1; j <= 8 - h - t; j++) g[++n] = "0"
				for (j = 1; j <= t; j++) g[++n] = tail[j]
			} else n = split(a, g, ":")
			if (n != 8) { print; next }
			start = 0; longest = 1; run = 0
			for (j = 1; j <= 8; j++) {
				sub(/^0+/, "", g[j]); if (g[j] == "") g[j] = "0"
				if (g[j] == "0") { if (++run > longest) { longest = run; start = j - run + 1 } } else run = 0
			}
			out = ""
			for (j = 1; j <= 8; j++)
				if (j == start) { out = out "::"; j += longest - 1 }
				else out = out (out == "" || out ~ /::$/ ? "" : ":") g[j]
			print out
		}'
}
# Fact: dovecot names the host's own address in each line, as lip=.
sources() {
	sed -E 's/lip=[^,]*//g' | grep -oE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b|[0-9a-f]{1,4}(:[0-9a-f]{0,4}){3,7}' |
		compress | top "${1:-10}" | label 2
}
# Policy: what a list leaves out is counted, as the rare is what a summary would otherwise hide.
top() {
	sort | uniq -c | sort -rn | awk -v n="${1:-15}" '
		NR <= n { print; next }
		{ kinds++; lines += $1 }
		END { if (kinds) printf "%7s %d more, %d lines\n", "+", kinds, lines }'
}
field() { sed -nE "s/.*\"$1\": \"?([^\",]*)\"?.*/\1/p"; }
# Fact: nginx logs a request whose line it can't parse without a method or protocol, and an HTTP/2 one it refuses for
# its :path without a path; such a request is named for what it lacks.
requests() {
	awk -v fields="$*" '
		function value(name, got) {
			return match($0, "\"" name "\": \"((\\\\.|[^\"\\\\])*)\"", got) ? got[1] : ""
		}
		function or_dash(v) { return v == "" ? "-" : v }
		{
			method = value("request_method"); path = value("request_uri"); sub(/\?.*/, "", path)
			if (method == "") request = "(no request line)"
			else request = method " " (path == "" ? "(no path, " value("server_protocol") ")" : path)
			line = or_dash(value("host")) " " request
			n = split(fields, names, " ")
			for (i = 1; i <= n; i++) line = line " " or_dash(value(names[i]))
			print line
		}'
}
reach() {
	if [[ -z $2 ]]; then
		echo "$1: nothing"
	elif [[ ${2:0:19} > $cutoff ]]; then
		echo "$1 from $2, after the cutoff: the span isn't all there"
	else
		echo "$1 from $2"
	fi
}

echo "===== $(hostname) since $cutoff$(date +%:z)"
echo "--- how far back each log reaches"
reach journal "$(journalctl -q -o short-iso --no-pager 2>/dev/null | head -1 | cut -d' ' -f1)"
if [[ -r /var/log/nginx ]]; then
	oldest=$(find /var/log/nginx -name 'access.log*' -readable -printf '%T@ %p\n' | sort -n | head -1 | cut -d' ' -f2-)
	reach nginx "$([[ -n $oldest ]] && zcat -f "$oldest" 2>/dev/null | head -1 | field time_iso8601)"
	unreadable=$(find /var/log/nginx -name 'access.log*' ! -readable | wc -l)
	((unreadable == 0)) || echo "nginx: $unreadable of its logs unreadable"
fi

echo "--- listening, but not on loopback, by unit"
listening=$(ss -Hltnu --cgroup 2>/dev/null)
status=$?
if ((status != 0)) || [[ -z $listening ]]; then
	echo "ss --cgroup gave nothing, status $status: the units are unknown"
	listening=$(ss -Hltnu)
fi
awk '$5 !~ /^(127\.|\[::1\]|\[::ffff:127\.)/ {
	unit = "-"
	for (i = 7; i <= NF; i++) if ($i ~ /^cgroup:/) { unit = $i; sub(/^cgroup:(.*\/)?/, "", unit) }
	print $1, $5, (unit == "" ? "-" : unit)
}' <<<"$listening" | sort -u

echo "--- units failed now"
systemctl --failed --plain --no-legend --no-pager 2>/dev/null | awk '{print $1}'
echo "--- units restarted, by unit"
journal _PID=1 -g 'Scheduled restart job' | grep -oE '^[^ ]+: Scheduled' | sed 's/: Scheduled$//' | top 10
echo "--- out of memory, processes killed"
journal -k -g 'Killed process' | grep -oE 'Killed process [0-9]+ \([^)]*\)' | sed -E 's/.*\((.*)\)$/\1/' | top 10
echo "--- units that failed, by unit"
journal _PID=1 -g 'Failed with result' | grep -oE '^[^ ]+: Failed with result' |
	sed -E 's/: Failed with result$//; s/@[^.]*\./@./' | top 10
echo "--- journald: lines dropped, by unit"
journal -u systemd-journald -g '^Suppressed' | sed -nE 's/^Suppressed ([0-9]+) messages from (.*)$/\2 \1/p' |
	awk '{ n[$1] += $2 } END { for (u in n) printf "%7d %s\n", n[u], u }' | sort -rn | head -10
echo "--- sudo and su, by user, as whom and command"
journal -t sudo -t su | sed -nE '
	s/^ *([^ ]+) : .*USER=([^ ;]+) ; COMMAND=([^ ]+).*/\1 as \2: \3/p
	s/^pam_unix\(([a-z-]+):auth\): authentication failure.* user=([^ ]*).*/\1: authentication failure for \2/p
	s/^(Successful su for [^ ]+ by [^ ]+|FAILED SU .*)$/\1/p' | sed -E 's#/nix/store/[a-z0-9]{32}-#/nix/store/…-#g' | top
# Dependency: nixos/smtp-guard.nix and nixos/apps/chat.nix log a refusal as "o11n-guard <unit>: ", 6 a minute at most.
echo "--- guards: connections refused, by guard, destination and port"
journal -k -g '^o11n-guard ' | sed -nE 's/^o11n-guard ([^:]+): .* DST=([^ ]+) .* DPT=([0-9]+).*/\1 \2 \3/p' | top 10

# Policy: a line that says something went as it should is counted, not listed by kind: what restarted and who logged
# in have sections of their own.
lifecycle='^(Starting|Started|Stopping|Stopped|Finished|Reloading|Reloaded) |\.service: (Deactivated successfully|Consumed )'
declare -A routine=(
	[sshd]='^(Connection from .* rdomain|Accepted |Postponed publickey|pam_unix\(sshd:session\): session (opened|closed)|User child is on pid|Server listening on|Received signal 15)'
	[postfix]='^(connect from |(Anonymous|Trusted|Verified) TLS connection established|[0-9A-Za-z]+: (client=|message-id=|removed$|from=<|to=<))'
	[dovecot]='^lmtp\([0-9]+\): (Connect|Disconnect) from local'
	[rspamd]='(^|; )(proxy; proxy_(accept_socket|milter_finish_handler)|map; http_map_finish: data is not modified|cfg; rspamd_worker_monitored_)'
	[keycloak]='^[0-9-]+ [0-9:,.]+ (INFO|DEBUG) '
)
# Policy: what the host says to its own mail server, as its monitoring does many times an hour, is routine.
own_mail() {
	if [[ $unit == postfix ]] && ((${#owns[@]})); then grep -vFf <(printf '[%s]\n' "${owns[@]}"); else cat; fi
}
for unit in sshd reverse-tunnel postfix dovecot rspamd keycloak; do
	log=$(journal -u "$unit" | grep -v '^statistics: ')
	[[ -n $log ]] || continue
	kinds=$(grep -vE "$lifecycle${routine[$unit]:+|${routine[$unit]}}" <<<"$log")
	kinds=$(own_mail <<<"$kinds")
	lines=$(grep -c . <<<"$log")
	echo "--- $unit: $lines lines, $((lines - $(grep -c . <<<"$kinds"))) of them routine; the rest by kind"
	grep . <<<"$kinds" | norm | top 20
	failures=$(grep -iE 'invalid|fail|denied|reject|penalty|lost|NOQUEUE|LOGIN_ERROR|error|blocked' <<<"$log" | own_mail)
	echo "--- $unit: failures, by kind"
	grep . <<<"$failures" | norm | top 10
	# Fact: the addresses in rspamd's lines are what it looked up, not who connected.
	[[ $unit == rspamd ]] && continue
	echo "--- $unit: sources of failures"
	sources 10 <<<"$failures"
	# Policy: a login that worked is listed by who and from where, as a password guessed shows there and nowhere else,
	# and the mail sent on by the recipient's domain, as a mailbox or an app that sends spam shows there first.
	case $unit in
	dovecot)
		echo "--- dovecot: logins, by user and source"
		sed -nE 's/.*-login: (Login|Logged in): user=<([^>]*)>.*rip=([^,]*).*/\2 \3/p' <<<"$log" | top 20 | label 3
		;;
	postfix)
		echo "--- postfix: logins, by user and source"
		sed -nE 's/.*client=[^[]*\[([^]]*)\].*sasl_username=([^ ,]+).*/\2 \1/p' <<<"$log" | top 20 | label 3
		echo "--- postfix: mail sent on, by status and the recipient's domain"
		grep -vE 'relay=[^,]*(lmtp|dovecot)' <<<"$log" |
			sed -nE 's/.* to=<[^@>]*@([^>]*)>.*, relay=.*, status=([a-z]+).*/\2 \1/p' | top 20
		;;
	esac
done

# Dependency: nixos/apps/mobilizon.nix has its container's console carry mobilizon's warnings and errors, as journald
# forwards them, after its uptime and the process, and Elixir writes them, after the time and metadata.
# Fact: a container's getty can leave its prompt before a line.
for unit in $(journalctl -q -F _SYSTEMD_UNIT 2>/dev/null | grep '^container@' | sort); do
	log=$(journal -u "$unit" | sed -nE 's/^.*\[ *[0-9]+\.[0-9]+\] [^ ]+\[[0-9]+\]: [0-9:.]+ ([^ []+=[^ ]* )*\[(warning|error)\] /[\2] /p')
	[[ -n $log ]] || continue
	echo "--- $unit: warnings and errors, by kind"
	sed -E 's/#PID<[0-9.]+>/#PID/g' <<<"$log" | norm | top 20
done

echo "--- sshd: users tried"
journal -u sshd | grep -oE '(Invalid|invalid|authenticating) user [^ ]+' | awk '{print $NF}' | top
echo "--- sshd: accepted, by user and source"
journal -u sshd | awk '/^Accepted (publickey|password|keyboard-interactive)/ {print $4, $6}' | top | label 3

if [[ -r /var/log/nginx ]]; then
	# Dependency: nixos/nginx.nix logs each request as JSON, its time first.
	log=$(find /var/log/nginx -name 'access.log*' -newermt "${cutoff/T/ }" -exec zcat -f {} + 2>/dev/null |
		awk -v cutoff="\"time_iso8601\": \"$cutoff" 'substr($0, 2, length(cutoff)) >= cutoff')
	echo "--- nginx: $(grep -c . <<<"$log") requests, by status"
	field status <<<"$log" | top 10
	echo "--- nginx: by host"
	field host <<<"$log" | top 20
	echo "--- nginx: 4xx by host, method and path"
	grep -aE '"status": "4' <<<"$log" | requests | top 25
	echo "--- nginx: 5xx by host, method, path and upstream status"
	grep -aE '"status": "5' <<<"$log" | requests upstream_status | sed -E 's/ [^ ]+$/ upstream&/' | top 20
	echo "--- nginx: POSTs to logins, by host, request and status"
	grep -a '"request_method": "POST"' <<<"$log" | requests status |
		grep -iE 'login|auth|token|xmlrpc|wp-|signin|session|admin|/api ' | top 20
	echo "--- nginx: logins that worked, POSTs answered with a redirect, by host, request and source"
	grep -a '"request_method": "POST"' <<<"$log" | grep -aE '"status": "30[23]"' | requests remote_addr |
		grep -iE ' [^ ]*(login|authenticate|signin)[^ ]* ' | top 20 | label 5
	echo "--- nginx: sources of 4xx, with the user agent they sent most"
	grep -aE '"status": "4' <<<"$log" | awk '
		match($0, /"remote_addr": "([^"]*)"/, addr) {
			agent = match($0, /"http_user_agent": "((\\.|[^"\\])*)"/, sent) && sent[1] != "" ? sent[1] : "-"
			requests[addr[1]]++
			if (++by[addr[1], agent] == 1) agents[addr[1]]++
			if (by[addr[1], agent] > most[addr[1]]) { most[addr[1]] = by[addr[1], agent]; agentOf[addr[1]] = agent }
		}
		END {
			for (a in requests)
				printf "%7d %s %s%s\n", requests[a], a, substr(agentOf[a], 1, 120),
					(agents[a] > 1 ? sprintf(" (+%d other agents)", agents[a] - 1) : "")
		}' | sort -rn | head -10 | label 2
fi

echo "--- fail2ban, by jail"
journal -u fail2ban | grep -oE '\[[a-z0-9-]+\] (Ban|Unban|Found|Restore Ban)' | top 20
# Policy: a jail that didn't start bans no one and logs nothing, so the jails it last started with are named, and how
# long it was down, when it banned no one.
echo "--- fail2ban: jails as it last started, and its stops"
journalctl -q -b -o cat -u fail2ban 2>/dev/null | awk '
	/Starting Fail2ban/ { delete jails }
	match($0, /Jail \047([^\047]+)\047 started/, m) { jails[m[1]] = 1 }
	END { n = asorti(jails, names); for (i = 1; i <= n; i++) printf "%s%s", names[i], (i < n ? " " : "\n") }'
journalctl -q --since="${cutoff/T/ }" -o short-unix -u fail2ban -g 'Exiting Fail2ban|Starting Fail2ban' 2>/dev/null | awk '
	/Exiting Fail2ban/ { down = int($1) }
	/Starting Fail2ban/ && down { gap = int($1) - down; n++; if (gap >= longest) { longest = gap; at = down }; down = 0 }
	END {
		if (n) printf "%d restarts, the longest down %ds, from %s\n", n, longest, strftime("%FT%T", at)
		if (down) printf "stopped at %s, not started since\n", strftime("%FT%T", down)
	}'

exit 0
