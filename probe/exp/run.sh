sw_vers -productVersion; W="$GITHUB_WORKSPACE/probe/exp"
D=$(mktemp -d ~/fence-data.XXXX); mkdir "$D/tmp"; C=$(mktemp -d ~/fence-code.XXXX); cp "$W/net.py" "$C/"; cd "$C"
PY=/Library/Developer/CommandLineTools/usr/bin/python3; [ -x $PY ] || PY=$(command -v python3)
$PY "$W/serve.py" & sleep 1
own4=$(ipconfig getifaddr en0); own6=$(ifconfig en0 | awk '/inet6/{print $2; exit}')
echo "== outside"; $PY net.py "$own4" "$own6"
names='(allow mach-lookup (global-name "com.apple.SystemConfiguration.DNSConfiguration") (global-name "com.apple.SystemConfiguration.configd") (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent") (global-name "com.apple.networkd") (global-name "com.apple.dnssd.service"))
(allow system-socket) (allow file-read-metadata (literal "/private/var/run")) (allow file-read* (literal "/private/var/run/mDNSResponder") (literal "/private/var/run/resolv.conf")) (allow network-outbound (literal "/private/var/run/mDNSResponder"))'
go() { # name, rules, command...
  name=$1; { cat "$W/base.sb"; echo "$names"; echo "$2"; } > /tmp/p.sb; shift 2
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$D" TMPDIR="$D/tmp/" LANG=en_US.UTF-8 perl -e 'alarm 45; exec @ARGV' sandbox-exec -f /tmp/p.sb -D HOME="$HOME" -D CODE="$C" -D DATA="$D" "$@" 2>&1); echo "== $name: $?"; echo "$out" | head -c 1800; echo
}
A='(allow network-outbound (remote ip "*:*")) (deny network-outbound (remote ip "localhost:*"))'
B='(allow network-outbound (remote ip "*:*")) (deny network-outbound (remote ip "localhost:*") (remote ip4 "localhost:*") (remote ip6 "localhost:*") (remote tcp6 "localhost:*"))'
F='(allow network-outbound (remote ip4 "*:*")) (deny network-outbound (remote ip "localhost:*"))'
for v in A B F; do go "$v" "${!v}" $PY net.py "$own4" "$own6"; done
go "F curl" "$F" /usr/bin/curl -sS -m 10 -o /dev/null -w '%{http_code} %{remote_ip}' https://www.google.com
go "F nscurl" "$F" /usr/bin/nscurl https://example.com
go "A nscurl" "$A" /usr/bin/nscurl https://example.com
kill %1
