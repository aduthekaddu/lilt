sw_vers -productVersion; xcode-select -p; ls -l /var/db/xcode_select_link
D=$(mktemp -d ~/fence-data.XXXX); mkdir "$D/tmp"; C=$(mktemp -d ~/fence-code.XXXX); cd "$C"
go() { # name, extra rules, command...
  name=$1; extra=$2; shift 2
  { cat "$GITHUB_WORKSPACE/probe/exp/base.sb"; echo "$extra"; } > /tmp/p.sb
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$D" TMPDIR="$D/tmp/" LANG=en_US.UTF-8 sandbox-exec -f /tmp/p.sb -D HOME="$HOME" -D CODE="$C" -D DATA="$D" "$@" 2>&1); echo "== $name: $? $out" | head -c 1500; echo
}
go plain '' /usr/bin/python3 -c 'print(6 * 7)'
sleep 1; sudo log show --last 20s --style compact --predicate 'sender == "Sandbox"' 2>/dev/null | grep -i "deny" | sed 's/.*Sandbox: //' | sort | uniq -c | sort -rn | head -40
go clt '' /Library/Developer/CommandLineTools/usr/bin/python3 -c 'print(6 * 7)'
go developer-dir '' /usr/bin/env DEVELOPER_DIR=/Library/Developer/CommandLineTools /usr/bin/python3 -c 'print(6 * 7)'
go git '' /usr/bin/git --version
go perl '' /usr/bin/perl -e 'print 42'
go ruby '' /usr/bin/ruby -e 'print 42'
go osa-js '' /usr/bin/osascript -l JavaScript -e '6*7'
go curl '' /usr/bin/curl --version
sleep 1; sudo log show --last 15s --style compact --predicate 'sender == "Sandbox"' 2>/dev/null | grep -i "deny" | sed 's/.*Sandbox: //' | sort | uniq -c | sort -rn | head -60
