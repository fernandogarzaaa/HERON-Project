# Temporary: finds why a login shell started as src/computers.rs starts one sometimes aborts.
cd "$(mktemp -d)"
echo "SHELL=$SHELL LANG=$LANG"; dscl . -read "/Users/$USER" UserShell; ls -la ~/.bash_profile ~/.bashrc ~/.profile ~/.zprofile 2>&1
echo '--- files (names and commands only)'; sed 's/=.*/=…/' ~/.bash_profile ~/.bashrc 2>/dev/null
cat > ssh <<'P'
#!/usr/bin/perl
use POSIX;
POSIX::setsid() unless $ENV{NOSID};
exec('/bin/sh', '-c', 'exec sh');
P
chmod +x ssh
script() { # login flag, close fd 3, shell
  printf '{\ncd "$HOME" || exit 1\nexec 3<&0 </dev/null\n( read -r _ <&3; kill -KILL 0 ) >/dev/null 2>&1 &\nend=$!\nwith=%s\n"$with" %s -c '"'"'pwd; echo hi'"'"' %s\ncode=$?\nkill -KILL "$end" 2>/dev/null\nexit "$code"\n}\n' "$3" "$1" "$2"
}
try() { # name, times, side by side, env, script
  bad=0; : > out
  for ((i = 0; i < $2; i += $3)); do
    for ((k = 0; k < $3; k++)); do
      (script "$5" "$6" "$7" > "s$k"; { cat "s$k"; sleep 2; } | env -i HOME="$HOME" PATH="$PATH" USER="$USER" LOGNAME="$LOGNAME" TMPDIR="$TMPDIR" $4 ./ssh > "o$k" 2>&1; echo "code $?" >> "o$k") &
    done
    wait; cat o? >> out
  done
  echo "$1: $(grep -c '^code 134' out) aborted of $(grep -c '^code' out)"; grep -v '^code 0\|^hi\|^/Users' out | sort | uniq -c | head -4
}
B=/bin/bash
try 'as it is, one at a time' 15 1 '' -l '3<&-' $B
try 'as it is, 8 side by side' 160 8 '' -l '3<&-' $B
try 'not a login shell' 160 8 '' '' '3<&-' $B
try 'fd 3 left open' 160 8 '' -l '' $B
try 'LANG set' 160 8 LANG=en_US.UTF-8 -l '3<&-' $B
try 'LC_ALL=C' 160 8 LC_ALL=C -l '3<&-' $B
try 'no session of its own' 160 8 NOSID=1 -l '3<&-' $B
try 'SHELL set' 160 8 SHELL=/bin/bash -l '3<&-' $B
try 'zsh' 160 8 '' -l '3<&-' /bin/zsh
try 'as it is, again' 160 8 '' -l '3<&-' $B
sleep 8
ls -t ~/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports | head -20
for f in $(grep -lE '"procName" ?: ?"(bash|sh|zsh)"' ~/Library/Logs/DiagnosticReports/*.ips | head -2); do echo "=== $f"; head -c 9000 "$f"; echo; done
