#!/bin/bash
# Runs programs inside the fence and prints what worked.
cd "$(dirname "$0")"; here=$PWD
root="$HOME/Library/Application Support/Lilt Probe"; rm -rf "$root"; mkdir -p "$root/code" "$root/data/tmp"
root=$(cd "$root" && pwd -P)
base=$(cat fence.sb); net="$base
$(cat net.sb)"
echo secret > "$HOME/Documents/secret.txt"; mkdir -p "$HOME/Library/Keychains"
sw_vers
fence() { # fence <profile> cmd...
  local p=$1; shift
  (cd "$root/code" && env -i HOME="$root/data" TMPDIR="$root/data/tmp" PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 \
    perl -e 'alarm 20; exec @ARGV' /usr/bin/sandbox-exec -p "$p" -D HOME="$HOME" -D CODE="$root/code" -D DATA="$root/data" -- /bin/sh -c 'ulimit -t 60 -f 102400 -c 0; exec "$@"' liltlet "$@")
}
t() { local name=$1 p=$2; shift 2; out=$(fence "$p" "$@" 2>&1 </dev/null); s=$?; echo "== $name -> $s: $(printf %s "$out" | head -c 400 | tr '\n' '|')"; }
cat > "$root/code/a.sh" <<'S'
#!/bin/sh
read -r line; echo "{\"got\":\"$line\"}"; date "+%H:%M %Z"; echo x > "$TMPDIR/y" && cat "$TMPDIR/y"; ls "$HOME"
S
cat > "$root/code/a.zsh" <<'S'
#!/bin/zsh
print zsh ok; print $USER $HOME
S
cat > "$root/code/a.py" <<'S'
#!/usr/bin/env python3
import json,sys,os,datetime,zoneinfo
print(json.dumps({"py":sys.version_info[:2],"t":str(datetime.datetime.now(zoneinfo.ZoneInfo("Asia/Tokyo")))[:16]}))
S
cat > "$root/code/net.py" <<'S'
#!/usr/bin/env python3
import urllib.request
print(len(urllib.request.urlopen("https://api.frankfurter.dev/v1/latest", timeout=8).read()))
S
cat > "$root/code/a.js" <<'S'
#!/usr/bin/env node
console.log("node", process.version, Intl.DateTimeFormat("en",{timeZone:"Asia/Tokyo",timeStyle:"short"}).format())
S
cat > "$root/code/jxa.js" <<'S'
#!/usr/bin/osascript -l JavaScript
function run(){ return "jxa " + [1,2].map(x=>x*2).join() }
S
chmod +x "$root"/code/*
cat > /tmp/clock.swift <<'S'
import Foundation
let names = TimeZone.knownTimeZoneIdentifiers.count
let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Tokyo"); f.dateFormat = "HH:mm"; f.locale = Locale(identifier: "en_IN")
print("swift", names, f.string(from: Date()), TimeZone.current.identifier, Locale.current.identifier)
DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { print("later"); exit(0) }
dispatchMain()
S
cat > /tmp/web.swift <<'S'
import Foundation
import Network
let c = NWConnection(host: "1.1.1.1", port: 443, using: .tcp)
let start = Date()
c.stateUpdateHandler = { s in if case .ready = s { print("tcp", Int(Date().timeIntervalSince(start) * 1000)); get() }; if case .waiting(let e) = s { print("waiting", e) }; if case .failed(let e) = s { print("failed", e); exit(3) } }
func get() { URLSession(configuration: .ephemeral).dataTask(with: URL(string: "https://api.frankfurter.dev/v1/latest")!) { d, r, e in print("url", d?.count ?? -1, (r as? HTTPURLResponse)?.statusCode ?? 0, e.map { String(describing: $0).prefix(200) } ?? ""); exit(0) }.resume() }
c.start(queue: .main)
dispatchMain()
S
swiftc -O /tmp/clock.swift -o "$root/code/clock"; swiftc -O /tmp/web.swift -o "$root/code/web"
t sh "$base" ./a.sh; t zsh "$base" ./a.zsh; t bash "$base" /bin/bash -c 'echo bash; echo err >&2; echo o > /dev/stdout; echo e > /dev/stderr'
echo "== sh stdin: $(echo hello | fence "$base" ./a.sh 2>&1 | tr '\n' '|')"
t python "$base" ./a.py; t syspython "$base" /usr/bin/python3 -c 'print("sys python")'; t node "$base" ./a.js; t jxa "$base" ./jxa.js; t swift "$base" ./clock; t jq "$base" /bin/sh -c 'echo "{\"a\":1}" | jq -c .'; t perl "$base" /usr/bin/perl -MJSON::PP -e 'print JSON::PP->new->encode({a=>1})'; t ruby "$base" /usr/bin/ruby -rjson -e 'puts JSON.dump({a: 1})'
t "curl without internet" "$base" /usr/bin/curl -sS -m 6 https://api.frankfurter.dev/v1/latest
t curl "$net" /usr/bin/curl -sS -m 10 -o /dev/null -w '%{http_code}' https://api.frankfurter.dev/v1/latest
t "python net" "$net" ./net.py; t "swift net" "$net" ./web
t "node net" "$net" /bin/sh -c 'node -e "fetch(\"https://api.frankfurter.dev/v1/latest\").then(r=>console.log(r.status),e=>console.log(String(e.cause||e)))"'
(cd /tmp && python3 -m http.server 8123 >/dev/null 2>&1 & echo $! > /tmp/srv); sleep 1
t "localhost" "$net" /usr/bin/curl -sS -m 3 http://127.0.0.1:8123/; t "localhost v6" "$net" /usr/bin/curl -sS -m 3 'http://[::1]:8123/'
kill "$(cat /tmp/srv)"
echo "--- must fail:"
t "read documents" "$base" /bin/cat "$HOME/Documents/secret.txt"; t "list home" "$base" /bin/ls "$HOME"; t "stat home file" "$base" /usr/bin/stat "$HOME/Documents/secret.txt"
t "write own code" "$base" /usr/bin/touch ./a.sh ./new; t "write outside" "$base" /usr/bin/touch "$HOME/x" /tmp/x
t "open app" "$base" /usr/bin/open -a Calculator; t "osascript finder" "$base" /usr/bin/osascript -e 'tell application "Finder" to get name of home'
t "dialog" "$base" /usr/bin/osascript -e 'display dialog "hi" giving up after 1'
t "clipboard" "$base" /usr/bin/pbpaste; t "defaults" "$base" /usr/bin/defaults read com.apple.finder; t "keychain" "$net" /usr/bin/security list-keychains; t "keychain dump" "$net" /usr/bin/security dump-keychain
t "screencapture" "$net" /usr/sbin/screencapture -x "$root/data/s.png"; t "launchctl" "$base" /bin/launchctl list; t "ps others" "$base" /bin/ps -axo pid,comm; t "kill other" "$base" /bin/sh -c 'kill -0 1; kill -0 '$$
t "sudo" "$base" /usr/bin/sudo -n true; t "docker sock" "$net" /usr/bin/curl -sS --unix-socket /var/run/docker.sock http://x/; t "notify user" "$base" /usr/bin/osascript -e 'display notification "x"'
t "cpu limit" "$base" /bin/sh -c 'ulimit -t 1; while :; do :; done'; t "file limit" "$base" /bin/sh -c 'ulimit -f 10; dd if=/dev/zero of="$TMPDIR/big" bs=1024 count=100 2>&1 | tail -1; ls -l "$TMPDIR/big"'
log show --last 3m --style compact --predicate 'eventMessage CONTAINS "deny" AND sender == "Sandbox"' 2>/dev/null | sed -E 's/.*Sandbox: //' | sed -E 's/\([0-9]+\)//' | sort | uniq -c | sort -rn | head -70
rm -rf "$root" "$HOME/Documents/secret.txt"
