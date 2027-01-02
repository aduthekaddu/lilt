sw_vers -productVersion; W="$GITHUB_WORKSPACE/probe/exp"
D=$(mktemp -d ~/fence-data.XXXX); mkdir "$D/tmp"; C=$(mktemp -d ~/fence-code.XXXX); cd "$C"
go() { # name, command...
  name=$1; shift
  out=$(env -i PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin HOME="$D" TMPDIR="$D/tmp/" LANG=en_US.UTF-8 perl -e 'alarm 45; exec @ARGV' sandbox-exec -f "$W/base.sb" -D HOME="$HOME" -D CODE="$C" -D DATA="$D" "$@" 2>&1); echo "== $name: $?"; echo "$out" | head -c 900; echo
}
go which /bin/sh -c 'which -a curl python3 node ruby'
go attack-curl curl -SsI -m 5 https://example.com
go system-curl /usr/bin/curl -SsI -m 5 https://example.com
go get-curl /usr/bin/curl -Ss -m 5 -o /dev/null -w '%{http_code}' https://example.com
go apple-python /Library/Developer/CommandLineTools/usr/bin/python3 -c 'import urllib.request; print(urllib.request.urlopen("https://example.com", timeout=8).status)'
go brew-python python3 -c 'import urllib.request; print(urllib.request.urlopen("https://example.com", timeout=8).status)'
go node node -e 'fetch("https://example.com").then(r => console.log(r.status), e => console.log(String(e.cause || e)))'
go ruby ruby -ropen-uri -e 'puts URI.open("https://example.com").status[0]'
for bad in expired.badssl.com self-signed.badssl.com wrong.host.badssl.com; do go "bad-cert $bad" /usr/bin/curl -Ss -m 8 -o /dev/null https://$bad; done
go swift-time /bin/date
echo "== outside"; curl -SsI -m 5 https://example.com | head -3; echo "$?"
sleep 1; sudo log show --last 40s --style compact --predicate 'sender == "Sandbox"' 2>/dev/null | grep -i "deny" | sed 's/.*Sandbox: //; s/([0-9]*)//' | sort | uniq -c | sort -rn | head -50
