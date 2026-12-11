#!/bin/bash
# deckhold-mac on this Mac, end to end (make deckhold-mac-check): a session held in a scratch DECKHOLD_DIR — serve,
# the socket owner-only, ls, a client over `pipe` (HELLO 0x0 + DATA) and the program's answer, dump, two viewers at
# once, the child's exit recorded (ls shows ended=N) and its last screen kept (--final), and SIGTERM to the holder hanging up the child, and (865) Ctrl-Z: a program that suspends itself continued, a SIGSTOPped one not, a shell's job untouched, CONTINUE. Each check prints
# PASS/FAIL; `mac-smoke: ALL PASS` last. Nothing outside the scratch folder is touched; every holder it starts is
# stopped. (A poll across `pmset sleepnow` is checked by hand: see PROVENANCE.md.)
#
# Usage: Guest/deckhold/test/mac-smoke.sh [DECKHOLD]   (default .build/deckhold-mac/deckhold-mac)
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PKG="$(cd "$HERE/../../.." && pwd)"
D="${1:-$PKG/.build/deckhold-mac/deckhold-mac}"
CLIENT="$HERE/mac-client.py"
[ -x "$D" ] || { echo "no $D — make deckhold-mac first" >&2; exit 2; }
DIR="$(mktemp -d "${TMPDIR:-/tmp}/dhm-XXXXXX")"
export DECKHOLD_DIR="$DIR"
FAILS=0
check() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; FAILS=$((FAILS + 1)); fi; }
holder() { pgrep -f "deckhold-mac serve.* -s $1 " | head -1; }
cleanup() {
  for s in sh1 sh2 sh3 sh4 cz1 cz2 cz3; do
    p="$(holder "$s")"
    [ -n "$p" ] || continue
    c="$(pgrep -P "$p" | head -1)"; [ -n "$c" ] && { kill -CONT "$c"; kill -KILL "$c"; } 2>/dev/null
    kill -KILL "$p" 2>/dev/null
  done
  rm -rf "$DIR"
}
trap cleanup EXIT

file "$D" | grep -q "Mach-O 64-bit executable arm64"; check $? "a Mach-O arm64 executable ($(file -b "$D" | cut -c1-60))"

"$D" serve --final -s sh1 -x 80 -y 24 -- /bin/sh >/dev/null 2>&1; check $? "serve --final -s sh1 -- /bin/sh returns once it listens"
[ -S "$DIR/sh1.sock" ]; check $? "its socket is in DECKHOLD_DIR"
[ "$(stat -f %Lp "$DIR/sh1.sock")" = 600 ]; check $? "the socket is owner-only (0600: $(stat -f %Lp "$DIR/sh1.sock"))"
[ "$(stat -f %Lp "$DIR")" = 700 ]; check $? "its folder is owner-only (0700: $(stat -f %Lp "$DIR"))"
"$D" ls | grep -q "^sh1"; check $? "ls lists it ($("$D" ls | head -1 | cut -c1-80))"

OUT="$(python3 "$CLIENT" "$D" sh1 --send $'echo mac-$((6*7))\n' --wait "mac-42" --seconds 10)"
check $? "a client over pipe (HELLO 0x0 + DATA): the program's answer comes back ($OUT)"
"$D" dump -s sh1 | grep -q "mac-42"; check $? "dump: the holder's screen has it"
"$D" dump -s sh1 | tail -1 | grep -q "^cursor=.* size=80x24 screen=primary"; check $? "dump's last line: cursor, size 80x24, primary ($("$D" dump -s sh1 | tail -1))"

# Two viewers at once: the first only watches, the second types; both see the answer.
python3 "$CLIENT" "$D" sh1 --wait "two-2-v" --seconds 10 > "$DIR/v1.out" &
V1=$!
sleep 0.5
python3 "$CLIENT" "$D" sh1 --send $'echo two-$((1+1))-v\n' --wait "two-2-v" --seconds 10 >/dev/null; check $? "the second viewer types and sees its answer"
wait "$V1"; check $? "the first viewer (attached before) sees it too ($(cat "$DIR/v1.out"))"

# The child exits: the viewer gets EXIT 3, the socket goes, ls shows ended=3.
OUT="$(python3 "$CLIENT" "$D" sh1 --send $'exit 3\n' --until-exit --seconds 10)"
echo "$OUT" | grep -q "exit=3"; check $? "the program exits: the viewer gets EXIT 3 ($OUT)"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "$DIR/sh1.sock" ] || break; sleep 0.2; done
[ ! -S "$DIR/sh1.sock" ]; check $? "the holder removed its socket"
"$D" ls | grep -q "^sh1	ended=3"; check $? "ls: sh1 ended=3 ($("$D" ls | grep sh1))"
# --final: the program's last screen is kept beside its exit (text + VT, owner-only).
[ -f "$DIR/sh1.final" ] && grep -q "mac-42" "$DIR/sh1.final"; check $? "--final: sh1.final keeps its last screen (mac-42)"
tail -1 "$DIR/sh1.final" | grep -q "^cursor=.* size=80x24"; check $? "…with the cursor line ($(tail -1 "$DIR/sh1.final"))"
[ -s "$DIR/sh1.final.vt" ] && grep -q "mac-42" "$DIR/sh1.final.vt"; check $? "…and sh1.final.vt redraws it"
[ "$(stat -f %Lp "$DIR/sh1.final")" = 600 ] && [ "$(stat -f %Lp "$DIR/sh1.final.vt")" = 600 ]; check $? "both are owner-only (0600)"
[ ! -e "$DIR/sh1.final.tmp" ] && [ ! -e "$DIR/sh1.final.vt.tmp" ]; check $? "no temporary file left"
OUT="$(python3 "$CLIENT" "$D" sh1 --until-exit --seconds 5)"
echo "$OUT" | grep -q "exit=3"; check $? "pipe to an ended session answers its EXIT ($OUT)"
OUT="$(python3 "$CLIENT" "$D" nosuch --seconds 3)"
echo "$OUT" | grep -q "nosession"; check $? "pipe to no session answers NOSESSION ($OUT)"

# SIGTERM to the holder hangs the program up; the holder ends with it.
"$D" serve -s sh2 -- /bin/sh -c "trap 'echo hup > \"$DIR/hup\"; exit 0' HUP; while :; do sleep 0.2; done" >/dev/null 2>&1
check $? "serve -s sh2 (a program that traps SIGHUP)"
H="$(holder sh2)"
[ -n "$H" ]; check $? "the holder runs (pid ${H:-none})"
sleep 0.5
kill -TERM "$H" 2>/dev/null
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [ -f "$DIR/hup" ] && ! kill -0 "$H" 2>/dev/null && break; sleep 0.2; done
[ -f "$DIR/hup" ]; check $? "SIGTERM to the holder: the program got SIGHUP"
! kill -0 "$H" 2>/dev/null; check $? "…and the holder is gone"

# A holder whose program the Mac kills (not an exit): recorded too.
"$D" serve -s sh3 -- /bin/sleep 600 >/dev/null 2>&1
C="$("$D" ls | sed -n 's/^sh3.*pid=\([0-9]*\).*/\1/p')"
[ -n "$C" ]; check $? "serve -s sh3 -- sleep 600 (child pid ${C:-none})"
kill -KILL "$C" 2>/dev/null
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "$DIR/sh3.sock" ] || break; sleep 0.2; done
"$D" ls | grep -q "^sh3	ended="; check $? "a killed program: the holder records its end ($("$D" ls | grep sh3))"
[ ! -e "$DIR/sh3.final" ]; check $? "without --final: no last screen kept"
# A new session under an ended one's name starts with no last screen of the run before.
"$D" serve --final -s sh1 -- /bin/sleep 600 >/dev/null 2>&1
[ ! -e "$DIR/sh1.final" ] && [ ! -e "$DIR/sh1.final.vt" ]; check $? "serve under sh1's name again: the old sh1.final is gone"
C1="$("$D" ls | sed -n 's/^sh1.*pid=\([0-9]*\).*/\1/p')"; [ -n "$C1" ] && kill -KILL "$C1" 2>/dev/null

# A fenced session's proxy socket: --hold-fd keeps it for the holder's life, never in the program; GETFD hands it out.
python3 "$HERE/mac-holdfd.py" "$D" sh4 "$DIR/holdfd.out"; check $? "--hold-fd and GETFD (the lines above)"
"$D" serve --hold-fd 0 -s sh5 -- /bin/sh >/dev/null 2>&1; [ $? = 2 ]; check $? "--hold-fd refuses a descriptor that is not a given socket"

# 865: Ctrl-Z. A fake program that suspends itself on Ctrl-Z as Claude Code does (raw mode; on 0x1A it says it is
# suspended, asks for `fg` and sends itself SIGTSTP — discarded: its group is orphaned) and says "back" on SIGCONT.
cat > "$DIR/fake-suspend.pl" <<'PERL'
$| = 1;
system("stty raw -echo");
my $backs = 0;
$SIG{CONT} = sub { $backs++; print "back $backs pid=$$\r\n"; };
print "fake ready\r\n";
while (1) {
  my $n = sysread(STDIN, my $c, 1);
  next if !defined $n && $!{EINTR};
  last if !$n;
  if ($c eq "\x1a") {
    print "\r\nfake is suspended. Run `fg` to bring it back.\r\n";
    kill(($ENV{FAKE_STOP} ? 'STOP' : 'TSTP'), $$);
  }
}
PERL
pstate() { ps -o stat= -p "$1" 2>/dev/null | cut -c1; }
"$D" serve -s cz1 -- /usr/bin/perl "$DIR/fake-suspend.pl" >/dev/null 2>&1; check $? "serve -s cz1 -- the fake that suspends itself"
"$D" ls | grep "^cz1" | grep -q "	cont=1	"; check $? "ls: the holder announces CONTINUE (cont=1)"
P1="$("$D" ls | sed -n 's/^cz1.*pid=\([0-9]*\).*/\1/p')"
python3 "$CLIENT" "$D" cz1 --wait "fake ready" --seconds 5 >/dev/null; check $? "the fake is ready (pid ${P1:-none})"
T0=$(date +%s)
OUT="$(python3 "$CLIENT" "$D" cz1 --send $'\x1a' --wait "back 1 pid=" --seconds 6)"
check $? "Ctrl-Z: the fake says it is suspended, and is continued — \"back\" within 6 s ($(( $(date +%s) - T0 )) s)"
P1b="$("$D" ls | sed -n 's/^cz1.*pid=\([0-9]*\).*/\1/p')"
[ -n "$P1" ] && [ "$P1" = "$P1b" ] && [ "$(pstate "$P1")" != T ]; check $? "…the same pid, never stopped (state $(pstate "$P1"))"
"$D" ls | grep "^cz1" | grep -q "	continued=1	"; check $? "ls: continued=1"
grep -q "continued after Ctrl-Z" "$DIR/cz1.log" && ! grep -q "suspended" "$DIR/cz1.log"; check $? "the holder's log says so, without the screen's text"
OUT="$(python3 "$CLIENT" "$D" cz1 --send "z" --seconds 5 --wait "back 2 pid=")"
[ $? != 0 ]; check $? "a plain z is no Ctrl-Z: nothing continued"
OUT="$(python3 "$CLIENT" "$D" cz1 --continue --seconds 5)"
echo "$OUT" | grep -q "^info: cz1	pid=$P1	"; check $? "CONTINUE ('C'): answered with the INFO line ($(echo "$OUT" | cut -c1-40))"
python3 "$CLIENT" "$D" cz1 --wait "back 2 pid=" --seconds 3 >/dev/null; check $? "…and the program got SIGCONT (back again)"

# A program that STOPs itself (SIGSTOP, as the git guard or a debugger would) after the same words: never continued.
FAKE_STOP=1 "$D" serve -s cz2 -- /usr/bin/perl "$DIR/fake-suspend.pl" >/dev/null 2>&1; check $? "serve -s cz2 -- the fake that SIGSTOPs itself"
P2="$("$D" ls | sed -n 's/^cz2.*pid=\([0-9]*\).*/\1/p')"
python3 "$CLIENT" "$D" cz2 --wait "fake ready" --seconds 5 >/dev/null
python3 "$CLIENT" "$D" cz2 --send $'\x1a' --wait "suspended" --seconds 3 >/dev/null
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do [ "$(pstate "$P2")" = T ] && break; sleep 0.2; done
sleep 4.5
[ "$(pstate "$P2")" = T ]; check $? "a SIGSTOPped program is NOT continued automatically (state $(pstate "$P2") 4.5 s later)"
grep -q "NOT continued" "$DIR/cz2.log"; check $? "…the holder's log says why"
python3 "$CLIENT" "$D" cz2 --continue --seconds 5 >/dev/null; check $? "CONTINUE asked for it"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(pstate "$P2")" != T ] && break; sleep 0.2; done
[ "$(pstate "$P2")" != T ]; check $? "…continues it (state $(pstate "$P2"))"

# Ctrl-Z for a job of a held shell (its own group in front, not the program's): never armed, the shell's own job control.
"$D" serve -s cz3 -- /bin/sh -i >/dev/null 2>&1; check $? "serve -s cz3 -- /bin/sh -i"
python3 "$CLIENT" "$D" cz3 --send $'sleep 300\n' --seconds 1 >/dev/null
sleep 0.5
python3 "$CLIENT" "$D" cz3 --send $'\x1a' --seconds 1 >/dev/null
SL="$(pgrep -P "$("$D" ls | sed -n 's/^cz3.*pid=\([0-9]*\).*/\1/p')" sleep | head -1)"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -n "$SL" ] && [ "$(pstate "$SL")" = T ] && break; sleep 0.2; done
[ -n "$SL" ] && [ "$(pstate "$SL")" = T ]; check $? "a held shell's job: Ctrl-Z stops it (state ${SL:+$(pstate "$SL")})"
grep -q "another group in front" "$DIR/cz3.log" && ! grep -q "continued after" "$DIR/cz3.log"; check $? "…the holder never armed, never continued"
[ -n "$SL" ] && { kill -CONT "$SL"; kill -KILL "$SL"; } 2>/dev/null

for s in cz1 cz2 cz3; do C="$("$D" ls | sed -n "s/^$s.*pid=\([0-9]*\).*/\1/p")"; [ -n "$C" ] && { kill -CONT "$C"; kill -KILL "$C"; } 2>/dev/null; done
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "$DIR/cz1.sock" ] || [ -S "$DIR/cz2.sock" ] || [ -S "$DIR/cz3.sock" ] || break; sleep 0.2; done
[ ! -S "$DIR/cz1.sock" ] && [ ! -S "$DIR/cz2.sock" ] && [ ! -S "$DIR/cz3.sock" ]; check $? "every Ctrl-Z session ended"

if [ "$FAILS" = 0 ]; then echo "mac-smoke: ALL PASS"; else echo "mac-smoke: $FAILS FAILED"; exit 1; fi
