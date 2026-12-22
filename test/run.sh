#!/bin/sh
# Test runner for tinyline; run it with sh or dash from the repo root; exit 0 only when every case passes.
# Every case runs under both /bin/sh and /bin/dash (when present). Needs jq, git, iconv, od, pgrep.
# TINYLINE=<path> tests another copy of the script (used to run mutants).

ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
TL=${TINYLINE:-$ROOT/tinyline}
FX=$ROOT/test/fixtures

# Hermetic git: no user or system config.
GIT_CONFIG_GLOBAL=/dev/null
GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM

T=$(mktemp -d "${TMPDIR:-/tmp}/tl.XXXXXX") || exit 1
case $T in /*/tl.??????) ;; *) echo "unexpected temp root" >&2; exit 1 ;; esac

# The runner's own teardown: unblock any FIFO reader, then remove its mktemp root.
cleanup() {
  if [ -p "$T/hang/.git/HEAD" ]; then exec 3<>"$T/hang/.git/HEAD"; exec 3>&-; fi
  rm -rf -- "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

np=0
nf=0
nsh=0
pass() { np=$((np + 1)); }
fail() { nf=$((nf + 1)); printf 'FAIL [%s] %s\n' "$TLSH" "$*" | cat -v; }
# ok NAME cmd...: pass when cmd succeeds
ok() { n=$1; shift; if "$@"; then pass; else fail "$n"; fi; }
# eq NAME GOT WANT
eq() { if [ "$2" = "$3" ]; then pass; else fail "$1: got [$2] want [$3]"; fi; }

# run FILE [VAR=value...]: stdout -> $T/o, stderr -> $T/e, exit status -> $rc
run() {
  rf=$1; shift
  env "$@" "$TLSH" "$TL" < "$rf" > "$T/o" 2> "$T/e"
  rc=$?
  if endsreset "$T/o"; then pass; else fail "every ESC line must end with ESC[0m [$rf $*]"; fi
}
# runj JSON [VAR=value...]
runj() {
  printf '%s' "$1" > "$T/in.json"; shift
  run "$T/in.json" "$@"
}
line() { sed -n "${1}p" "$T/o"; }
nlines() { wc -l < "$T/o" | tr -d ' '; }

# outclean FILE: valid UTF-8, no control, no 7F, no C2 80-9F, no U+2028/2029, no Cf.
# The od check is independent of jq; the jq check covers all of \p{Cc}\p{Cf}\p{Zl}\p{Zp}.
outclean() {
  iconv -f UTF-8 -t UTF-8 < "$1" > /dev/null 2>&1 || return 1
  if od -An -v -tx1 < "$1" | tr '\n' ' ' | sed 's/^/ /' \
    | grep -Eq ' (0[0-9b-f]|1[0-9a-f]|7f|c2 [89][0-9a-f]|e2 80 (8[b-f]|a[89a-e])|e2 81 a[0-4]|ef bb bf) '; then
    return 1
  fi
  jq -R -s -e 'gsub("\n"; "") | test("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]") | not' < "$1" > /dev/null 2>&1
}
# escsane FILE: valid UTF-8; the only control characters are ESC [ digits/; m
escsane() {
  iconv -f UTF-8 -t UTF-8 < "$1" > /dev/null 2>&1 || return 1
  jq -R -s -e 'gsub("\u001b\\[[0-9;]*m"; "") | gsub("\n"; "") | test("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]") | not' < "$1" > /dev/null 2>&1
}
# endsreset FILE: every line that holds an ESC ends with ESC [ 0 m (a coloured span is always closed)
endsreset() {
  jq -R -s -e 'split("\n") | map(select(test("\u001b"))) | all(endswith("\u001b[0m"))' < "$1" > /dev/null 2>&1
}
# badnum: the output holds a null, an exponent, NaN or Infinity
badnum() { grep -Eq 'null|e\+|NaN|nan|Infinity' "$T/o"; }
# nogit: the fake git was never started
nogit() { [ ! -s "$T/gitlog" ]; }
resetgit() { : > "$T/gitlog"; }
noesc() { [ "$(tr -cd '\033' < "$T/o" | wc -c | tr -d ' ')" -eq 0 ]; }

mkdir "$T/fakebin" "$T/nojq" "$T/nogit"
cat > "$T/fakebin/git" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TL_GITLOG"
[ -n "$TL_GIT_OUT" ] && printf '%s\n' "$TL_GIT_OUT"
case $* in *rev-parse*) exit 0 ;; esac
exit "${TL_GIT_RC:-128}"
EOF
chmod +x "$T/fakebin/git"
: > "$T/gitlog"
for c in cat sleep jq; do
  p=$(command -v "$c") && ln -s "$p" "$T/nogit/$c"
done
p=$(command -v cat) && ln -s "$p" "$T/nojq/cat"

# The working directory of every run holds real directories named like hostile paths, so only
# tinyline's own validation (not a missing directory) keeps them away from git.
mkdir -p "$T/cwd/rel/dir" "$T/cwd/-x" || exit 1
cd "$T/cwd" || exit 1

# A repo whose .git/HEAD is a FIFO (a reader blocks until a writer opens it).
git init -q "$T/hang" && mv "$T/hang/.git/HEAD" "$T/hang/.git/HEAD.orig" && mkfifo "$T/hang/.git/HEAD" \
  || { echo "cannot build the FIFO repo" >&2; exit 1; }
printf '{"workspace":{"current_dir":"%s"}}' "$T/hang" > "$T/hang.json"

# win EXTRA: a JSON with a model, a harmless folder and the EXTRA members
win() { printf '{"model":{"display_name":"M"},"workspace":{"current_dir":"/nonexistent-tl/proj"}%s}' "$1"; }

# l2 NAME EXTRA WANT: line 2 equals WANT (WANT empty: only line 1 is printed)
l2() {
  runj "$(win "$2")" NO_COLOR=1
  eq "$1 rc" "$rc" 0
  eq "$1 line1" "$(line 1)" '[M] proj'
  if [ -z "$3" ]; then eq "$1 only line 1" "$(nlines)" 1; else eq "$1" "$(line 2)" "$3"; fi
  if badnum; then fail "$1: null, exponent or NaN in the output"; else pass; fi
}

# gitrun JSON [rc [out]]: run with the fake git first on PATH
gitrun() {
  resetgit
  runj "$1" NO_COLOR=1 PATH="$T/fakebin:$PATH" TL_GITLOG="$T/gitlog" TL_GIT_RC="${2:-128}" TL_GIT_OUT="$3"
}

run_all() {
  TLSH=$1
  NOW=$(date +%s)
  nsh=$((nsh + 1))
  S=$T/s$nsh
  mkdir "$S"

  # --- controls for the output checkers: each must flag a known-bad input and pass a known-good one
  printf 'Context \342\226\210\342\226\221 42%% | \342\217\261 1h 2m\n' > "$T/c.good"
  ok "control: clean text passes outclean" outclean "$T/c.good"
  for bad in '\033' '\302\233' '\342\200\256' '\342\200\213' '\357\273\277' '\177' '\007' '\342\200\250' '\377'; do
    printf "a${bad}b\\n" > "$T/c.bad"
    if outclean "$T/c.bad"; then fail "control: outclean missed $bad"; else pass; fi
  done
  printf '\033[32mx\033[0m \033[2my\033[0m\n' > "$T/c.esc"
  ok "control: SGR passes escsane" escsane "$T/c.esc"
  printf '\033]8;;x\033\\y\n' > "$T/c.esc"
  if escsane "$T/c.esc"; then fail "control: escsane missed OSC 8"; else pass; fi

  printf '\033[2mx\033[0m \033[38;5;117m44%%\033[0m\n' > "$T/c.rst"
  ok "control: closed spans pass endsreset" endsreset "$T/c.rst"
  printf '\033[2mx\033[0m \033[38;5;117m44%%\n' > "$T/c.rst"
  if endsreset "$T/c.rst"; then fail "control: endsreset missed a missing final reset"; else pass; fi
  printf 'plain\n\033[2mx\033[0m\n' > "$T/c.rst"
  ok "control: a line with no ESC is skipped by endsreset" endsreset "$T/c.rst"

  # --- the owner-shaped fixture, with a runtime reset time
  jq --argjson r "$((NOW + 3 * 86400 + 11 * 3600 + 1800))" '.rate_limits.seven_day.resets_at = $r' "$FX/owner.json" > "$T/owner.json"
  run "$T/owner.json" NO_COLOR=1
  eq "owner rc" "$rc" 0
  eq "owner line1" "$(line 1)" '[Opus 5.5] .claude'
  eq "owner line2" "$(line 2)" 'Context ████░░░░░░ 42% | Weekly ████░░░░░░ 42% (3d 11h / Weekly) | ⏱ 452h 22m'
  eq "owner lines" "$(nlines)" 2

  # --- usage windows chosen by the data
  R3D=$((NOW + 3 * 86400 + 11 * 3600 + 1800))
  R2H=$((NOW + 2 * 3600 + 30 * 60 + 30))
  l2 "weekly only" ",\"rate_limits\":{\"seven_day\":{\"used_percentage\":42,\"resets_at\":$R3D}}" \
    'Weekly ████░░░░░░ 42% (3d 11h / Weekly)'
  l2 "5h then weekly" ",\"rate_limits\":{\"seven_day\":{\"used_percentage\":42,\"resets_at\":$R3D},\"five_hour\":{\"used_percentage\":25,\"resets_at\":$R2H}}" \
    '5h ███░░░░░░░ 25% (2h 30m / 5h) | Weekly ████░░░░░░ 42% (3d 11h / Weekly)'
  l2 "spend" ",\"rate_limits\":{\"spend_limit\":{\"used_percentage\":62.8,\"resets_at\":$((NOW + 86400 + 2 * 3600 + 1800))}}" \
    'Spend ██████░░░░ 62% (1d 2h / Spend)'
  l2 "no rate_limits" '' ''
  l2 "rate_limits empty" ',"rate_limits":{}' ''
  l2 "context null" ',"context_window":{"used_percentage":null}' ''
  l2 "context absent" ',"context_window":{}' ''

  # --- durations
  l2 "0 ms" ',"cost":{"total_duration_ms":0}' '⏱ 0m'
  l2 "59 min" ',"cost":{"total_duration_ms":3540000}' '⏱ 59m'
  l2 "1 h" ',"cost":{"total_duration_ms":3600000}' '⏱ 1h 0m'
  l2 "452h 22m" ',"cost":{"total_duration_ms":1628520000}' '⏱ 452h 22m'
  l2 "1e13 ms" ',"cost":{"total_duration_ms":1e13}' '⏱ 2777777h 46m'

  # --- resets
  W42() { printf ',"rate_limits":{"seven_day":{"used_percentage":42,"resets_at":%s}}' "$1"; }
  l2 "resets past" "$(W42 $((NOW - 100)))" 'Weekly ████░░░░░░ 42% (Weekly)'
  l2 "resets now" "$(W42 "$NOW")" 'Weekly ████░░░░░░ 42% (Weekly)'
  l2 "resets in 30 s" "$(W42 $((NOW + 30)))" 'Weekly ████░░░░░░ 42% (0m / Weekly)'
  l2 "resets in minutes" "$(W42 $((NOW + 5 * 60 + 30)))" 'Weekly ████░░░░░░ 42% (5m / Weekly)'
  l2 "resets in hours" "$(W42 "$R2H")" 'Weekly ████░░░░░░ 42% (2h 30m / Weekly)'
  l2 "resets in days" "$(W42 $((NOW + 2 * 86400 + 3 * 3600 + 1800)))" 'Weekly ████░░░░░░ 42% (2d 3h / Weekly)'
  l2 "resets in 401 days" "$(W42 $((NOW + 401 * 86400)))" 'Weekly ████░░░░░░ 42% (Weekly)'
  l2 "resets absent" ',"rate_limits":{"seven_day":{"used_percentage":42}}' 'Weekly ████░░░░░░ 42% (Weekly)'
  for v in 'NaN' '1e1000' '-5' '"x"' '1e300' '{}' 'null'; do
    l2 "resets $v" "$(W42 "$v")" 'Weekly ████░░░░░░ 42% (Weekly)'
  done

  # --- bars and numbers
  for p in '0:░░░░░░░░░░ 0' '4:░░░░░░░░░░ 4' '5:█░░░░░░░░░ 5' '95:██████████ 95' '100:██████████ 100' \
    '150:██████████ 150' '42.9:████░░░░░░ 42' '1e16:██████████ 999' '1e300:██████████ 999'; do
    l2 "bar ${p%%:*}" ",\"context_window\":{\"used_percentage\":${p%%:*}}" "Context ${p#*:}%"
  done
  l2 "context -0" ',"context_window":{"used_percentage":-0}' 'Context ░░░░░░░░░░ 0%'
  l2 "weekly -0" ',"rate_limits":{"seven_day":{"used_percentage":-0}}' 'Weekly ░░░░░░░░░░ 0% (Weekly)'
  for v in 'NaN' '1e1000' '-5' '"50"' '{}' '[]' 'true' 'false' '-1e1000'; do
    l2 "context $v" ",\"context_window\":{\"used_percentage\":$v}" ''
    l2 "weekly $v" ",\"rate_limits\":{\"seven_day\":{\"used_percentage\":$v}}" ''
    l2 "5h $v" ",\"rate_limits\":{\"five_hour\":{\"used_percentage\":$v}}" ''
    l2 "spend $v" ",\"rate_limits\":{\"spend_limit\":{\"used_percentage\":$v}}" ''
  done
  for v in 'NaN' '1e1000' '-5' '"5"' '{}' '[]' '1e300' '1e14' 'null'; do
    l2 "duration $v" ",\"cost\":{\"total_duration_ms\":$v}" ''
  done

  # --- Context follows the model's full window: total_input_tokens * 100 / context_window_size
  cw() { printf ',"context_window":{%s}' "$1"; }
  l2 "model window real case" "$(cw '"total_input_tokens":229277,"context_window_size":1000000,"used_percentage":57')" 'Context ██░░░░░░░░ 22%'
  l2 "model window tokens only, no percentage" "$(cw '"total_input_tokens":500000,"context_window_size":1000000')" 'Context █████░░░░░ 50%'
  l2 "model window over 100" "$(cw '"total_input_tokens":2500000,"context_window_size":1000000,"used_percentage":10')" 'Context ██████████ 250%'
  l2 "model window overflow" "$(cw '"total_input_tokens":1e300,"context_window_size":1e-300,"used_percentage":10')" 'Context ██████████ 999%'
  l2 "model window overflow 1.7e308" "$(cw '"total_input_tokens":1.7e308,"context_window_size":1e-300')" 'Context ██████████ 999%'
  l2 "model window zero tokens, null percentage" "$(cw '"total_input_tokens":0,"context_window_size":1000000,"used_percentage":null')" ''
  l2 "model window zero tokens, percentage 42" "$(cw '"total_input_tokens":0,"context_window_size":1000000,"used_percentage":42')" 'Context ████░░░░░░ 42%'
  for v in '0' 'null' '-1' '"1000000"' 'NaN' '1e1000' '-1e1000' '{}' 'true'; do
    l2 "model window size $v falls back" "$(cw "\"total_input_tokens\":500000,\"context_window_size\":$v,\"used_percentage\":42")" 'Context ████░░░░░░ 42%'
    l2 "model window tokens $v falls back" "$(cw "\"total_input_tokens\":$v,\"context_window_size\":1000000,\"used_percentage\":42")" 'Context ████░░░░░░ 42%'
  done
  l2 "model window size absent falls back" "$(cw '"total_input_tokens":500000,"used_percentage":42')" 'Context ████░░░░░░ 42%'
  l2 "model window tokens absent falls back" "$(cw '"context_window_size":1000000,"used_percentage":42')" 'Context ████░░░░░░ 42%'
  l2 "model window size absent, no percentage" "$(cw '"total_input_tokens":500000')" ''
  # colour follows the model number: 95 reported, 22% of the model -> blue; yellow and red by tokens
  for p in '229277:95:38;5;117:2:22' '700000:10:33:7:70' '950000:10:31:10:95'; do
    tk=${p%%:*}; rest=${p#*:}; up=${rest%%:*}; rest=${rest#*:}; fc=${rest%%:*}; rest=${rest#*:}; kk=${rest%%:*}; nn=${rest#*:}
    F="$(printf '\033')[${fc}m"; Eo=$(printf '\033'); Do="${Eo}[2m"; Ro="${Eo}[0m"; Go="${Eo}[38;5;238m"
    runj "$(win "$(cw "\"total_input_tokens\":$tk,\"context_window_size\":1000000,\"used_percentage\":$up")")" NO_COLOR=
    bo=
    [ "$kk" -gt 0 ] && bo="$F$(printf '█%.0s' $(seq 1 "$kk"))"
    [ "$kk" -lt 10 ] && bo="$bo$Go$(printf '█%.0s' $(seq 1 $((10 - kk))))"
    eq "model window colour $tk/$up" "$(line 2)" "${Do}Context${Ro} ${bo}${Ro} ${F}${nn}%${Ro}"
    cp "$T/o" "$T/o.col"
    ok "model window colour $tk/$up escsane" escsane "$T/o.col"
  done

  # --- colour on (NO_COLOR empty): the expected bytes follow the spec text (X1-X3), built from its notation:
  # E = ESC, F = fill code, G = dark grey, D = dim, R = reset
  E=$(printf '\033'); G="${E}[38;5;238m"; D="${E}[2m"; R="${E}[0m"
  # cellsof N: N times the block character
  cellsof() { cc=; ci=0; while [ "$ci" -lt "$1" ]; do cc="${cc}█"; ci=$((ci + 1)); done; printf '%s' "$cc"; }
  # barof F K: the bar part of X1: fill part only when K > 0, grey part only when K < 10
  barof() {
    bo=
    [ "$2" -gt 0 ] && bo="$1$(cellsof "$2")"
    [ "$2" -lt 10 ] && bo="$bo$G$(cellsof $((10 - $2)))"
    printf '%s' "$bo"
  }
  # colour boundaries, raw value : fill code : filled cells : shown number
  for p in '0:38;5;117:0:0' '4:38;5;117:0:4' '5:38;5;117:1:5' '69:38;5;117:7:69' '69.9:38;5;117:7:69' \
    '70:33:7:70' '89:33:9:89' '89.9:33:9:89' '90:31:9:90' '100:31:10:100' '150:31:10:150'; do
    pv=${p%%:*}; rest=${p#*:}; fc=${rest%%:*}; rest=${rest#*:}; kk=${rest%%:*}; nn=${rest#*:}
    F="${E}[${fc}m"
    runj "$(win ",\"context_window\":{\"used_percentage\":$pv}")" NO_COLOR=
    eq "colour $pv line 1 (no colour)" "$(line 1)" '[M] proj'
    eq "colour $pv" "$(line 2)" "${D}Context${R} $(barof "$F" "$kk")${R} ${F}${nn}%${R}"
    cp "$T/o" "$T/o.col"
    ok "colour $pv escsane" escsane "$T/o.col"
  done
  # X3 literal: the exact bytes of the three owner-named lines (Context 0, Context 100 included)
  F="${E}[38;5;117m"
  runj "$(win ',"context_window":{"used_percentage":0}')" NO_COLOR=
  eq "X3 Context 0" "$(line 2)" "${D}Context${R} ${G}██████████${R} ${F}0%${R}"
  runj "$(win ',"context_window":{"used_percentage":100}')" NO_COLOR=
  eq "X3 Context 100" "$(line 2)" "${D}Context${R} ${E}[31m██████████${R} ${E}[31m100%${R}"
  xo=$(printf ',"context_window":{"used_percentage":44},"rate_limits":{"seven_day":{"used_percentage":44,"resets_at":%s}},"cost":{"total_duration_ms":1687740000}' "$((NOW + 2 * 86400 + 18 * 3600 + 1800))")
  runj "$(win "$xo")" NO_COLOR=
  eq "X3 owner-shaped line 1" "$(line 1)" '[M] proj'
  eq "X3 owner-shaped line 2" "$(line 2)" "${D}Context${R} ${F}████${G}██████${R} ${F}44%${R} ${D}|${R} ${D}Weekly${R} ${F}████${G}██████${R} ${F}44%${R} ${D}(2d 18h / Weekly)${R} ${D}|${R} ${D}⏱ 468h 49m${R}"
  eq "X3 owner-shaped lines" "$(nlines)" 2
  # a window with no reset time, dim parts, and a 5h window in warning colour
  runj "$(win ',"rate_limits":{"five_hour":{"used_percentage":75}}')" NO_COLOR=
  eq "5h 75 no reset" "$(line 2)" "${D}5h${R} $(barof "${E}[33m" 8)${R} ${E}[33m75%${R} ${D}(5h)${R}"
  run "$T/owner.json" NO_COLOR=
  if noesc; then fail "NO_COLOR empty: colour should be on"; else pass; fi
  run "$T/owner.json" NO_COLOR=1
  ok "NO_COLOR=1: no ESC at all" noesc

  # --- shape [C1]: exactly one line 1 with ? parts, exit 0
  for s in '' '{' '[' 'null' '"str"' '5' '{} {}' '{"model":"x"}' '{"model":{"display_name":5}}' \
    '{"model":{"display_name":"\ud800"}}' '{"rate_limits":[1]}' '{"rate_limits":"x"}' '{"workspace":[]}' \
    '{"workspace":{"current_dir":5},"cwd":[]}' '{"context_window":[],"cost":5}'; do
    runj "$s" NO_COLOR=1
    eq "shape [$s] rc" "$rc" 0
    eq "shape [$s] one line" "$(nlines)" 1
    case $(line 1) in *'?'*) pass ;; *) fail "shape [$s]: no ? part in [$(line 1)]" ;; esac
  done
  runj '{"model":{"display_name":"A"},"model":{"display_name":"B"}}' NO_COLOR=1
  eq "duplicate key last wins" "$(line 1)" '[B] ?'
  printf '' > "$T/empty"
  run "$T/empty" NO_COLOR=1
  eq "empty stdin line" "$(line 1)" '[?] ?'
  eq "empty stdin rc" "$rc" 0
  run /dev/null NO_COLOR=1
  eq "stdin /dev/null" "$(line 1)" '[?] ?'

  # --- model: display_name, else id, else ?
  runj '{"model":{"display_name":"","id":"claude-x"}}' NO_COLOR=1
  eq "model id fallback" "$(line 1)" '[claude-x] ?'
  runj '{"model":{"display_name":"​\u001b","id":"claude-y"}}' NO_COLOR=1
  eq "model empty after sanitising -> id" "$(line 1)" '[claude-y] ?'
  runj '{"model":{"display_name":"​","id":"\u001b"}}' NO_COLOR=1
  eq "model empty both -> ?" "$(line 1)" '[?] ?'
  runj '{"model":{"display_name":"Opus"},"workspace":{"current_dir":"/nonexistent-tl/a/b///"}}' NO_COLOR=1
  eq "folder trailing slashes" "$(line 1)" '[Opus] b'
  runj '{"workspace":{"current_dir":"/"}}' NO_COLOR=1
  eq "folder root" "$(line 1)" '[?] /'
  runj '{"cwd":"/nonexistent-tl/viacwd"}' NO_COLOR=1
  eq "folder from cwd" "$(line 1)" '[?] viacwd'

  # --- effort [E1, X4]: .effort.level inside the model brackets, sanitised, spaces trimmed
  # l1 NAME EXTRA WANT: line 1 equals WANT and it is the only line
  l1() {
    runj "$(win "$2")" NO_COLOR=1
    eq "$1 rc" "$rc" 0
    eq "$1" "$(line 1)" "$3"
    eq "$1 one line" "$(nlines)" 1
  }
  # eff NAME JSONSTRING WANT: the effort level is the JSON string, written with JSON escapes
  eff() { l1 "effort $1" ",\"effort\":{\"level\":\"$2\"}" "$3"; }
  for lv in low medium high xhigh max ultra; do eff "$lv" "$lv" "[M · $lv] proj"; done
  l1 "effort absent" '' '[M] proj'
  for v in '""' '5' '{}' 'null' '[]' '["high"]' 'true' '-1' '1.5'; do
    l1 "effort level $v" ",\"effort\":{\"level\":$v}" '[M] proj'
  done
  for v in 'null' '"high"' '[]' '5' '{}' '{"level":"high","x":1}'; do
    case $v in *level*) l1 "effort $v" ",\"effort\":$v" '[M · high] proj' ;; *) l1 "effort $v" ",\"effort\":$v" '[M] proj' ;; esac
  done
  runj '{"effort":{"level":"high"}}' NO_COLOR=1
  eq "effort with model absent" "$(line 1)" '[? · high] ?'
  runj '{"model":{"display_name":"Opus 5.5"},"effort":{"level":"high"},"workspace":{"current_dir":"/nonexistent-tl/x"}}' NO_COLOR=1
  eq "effort sample" "$(line 1)" '[Opus 5.5 · high] x'
  eff "spaces trimmed" '  high  ' '[M · high] proj'
  eff "only spaces" '   ' '[M] proj'
  eff "inner space kept" 'hi gh' '[M · hi gh] proj'
  eff "tab removed" '\t high' '[M · high] proj'
  eff "CSI" '\u001b[31mhigh\u001b[0m' '[M · [31mhigh[0m] proj'
  eff "OSC 8" '\u001b]8;;http://x\u001b\\evil\u001b]8;;\u001b\\' '[M · ]8;;http://x\evil]8;;\] proj'
  eff "BEL" 'hi\u0007gh' '[M · high] proj'
  eff "U+009B" '\u009b31mhigh' '[M · 31mhigh] proj'
  eff "U+202E" '\u202ehigh' '[M · high] proj'
  eff "ZWSP" 'hi\u200bgh' '[M · high] proj'
  eff "BOM" '\ufeffhigh' '[M · high] proj'
  eff "ZWSP only" '\u200b' '[M] proj'
  eff "U+2028" 'hi\u2028gh' '[M · high] proj'
  eff "NUL" 'hi\u0000gh' '[M · high] proj'
  eff "literal backslash-e" '\\e[31mhigh' '[M · \e[31mhigh] proj'
  eff "literal backslash-033" '\\033]8;;x\\033\\\\' '[M · \033]8;;x\033\\] proj'
  eff "literal backslash-x1b" '\\x1b[0m' '[M · \x1b[0m] proj'
  jq -n '{model: {display_name: "M"}, workspace: {current_dir: "/nonexistent-tl/proj"}, effort: {level: ("e" * 5000)}}' > "$T/effl.json"
  run "$T/effl.json" NO_COLOR=1
  eq "effort 5000 chars cut to 40" "$(line 1)" "[M · $(jq -n -r '"e" * 40')] proj"
  printf '{"model":{"display_name":"M"},"effort":{"level":"a\377b\200c"}}' > "$T/effraw.json"
  run "$T/effraw.json" NO_COLOR=1
  cp "$T/o" "$T/o.keep"
  ok "effort raw invalid UTF-8 -> valid output" outclean "$T/o.keep"
  eq "effort raw invalid UTF-8 rc" "$rc" 0
  # a raw ESC byte or a lone surrogate makes the whole input invalid JSON: the existing [?] ? fallback
  printf '{"model":{"display_name":"M"},"effort":{"level":"a\033[31mb"}}' > "$T/effesc.json"
  run "$T/effesc.json" NO_COLOR=1
  eq "effort raw ESC byte -> invalid JSON" "$(line 1)" '[?] ?'
  eq "effort raw ESC byte rc" "$rc" 0
  runj '{"model":{"display_name":"M"},"effort":{"level":"\ud800"}}' NO_COLOR=1
  eq "effort lone surrogate -> invalid JSON" "$(line 1)" '[?] ?'
  # every hostile effort again with colour on: line 1 stays free of ESC, output sane
  for h in '\u001b[31mhigh\u001b[0m' '\u001b]8;;http://x\u0007evil\u001b]8;;\u0007' '\u009b31m' '\u202ehigh' '\\e[31m'; do
    runj "$(win ",\"effort\":{\"level\":\"$h\"}")" NO_COLOR=
    cp "$T/o" "$T/o.keep"
    ok "effort $h coloured output sane" escsane "$T/o.keep"
    ok "effort $h coloured: no ESC on line 1" noesc
    runj "$(win ",\"effort\":{\"level\":\"$h\"}")" NO_COLOR=1
    cp "$T/o" "$T/o.keep"
    ok "effort $h output clean" outclean "$T/o.keep"
  done

  # --- hostile strings [B1, B7]
  for f in hostile-model hostile-literal hostile-folder; do
    run "$FX/$f.json" NO_COLOR=1
    cp "$T/o" "$T/o.keep"
    eq "$f rc" "$rc" 0
    ok "$f output clean" outclean "$T/o.keep"
    run "$FX/$f.json" NO_COLOR=
    cp "$T/o" "$T/o.keep"
    ok "$f coloured output sane" escsane "$T/o.keep"
  done
  run "$FX/hostile-model.json" NO_COLOR=1
  eq "hostile model" "$(line 1)" '[[31m]8;;http://xlink]8;;P1$r\31mOK] ?'
  run "$FX/hostile-folder.json" NO_COLOR=1
  eq "hostile folder" "$(line 1)" '[M] ]8;;xevildir'
  run "$FX/hostile-literal.json" NO_COLOR=1
  for lit in '\033]8;;x\033\\' '\e[31m' '\x1b'; do
    if grep -F -q -- "$lit" "$T/o"; then pass; else fail "literal text $lit not shown literally"; fi
  done
  if noesc; then pass; else fail "hostile-literal: ESC byte in output"; fi
  jq -n '{model: {display_name: ("A" * 5000)}, workspace: {current_dir: ("/nonexistent-tl/" + ("B" * 5000))}}' > "$T/long.json"
  run "$T/long.json" NO_COLOR=1
  eq "5000-char strings line" "$(line 1)" "[$(jq -n -r '"A" * 40')] $(jq -n -r '"B" * 40')"
  printf '{"model":{"display_name":"a\377b\200c"},"workspace":{"current_dir":"/nonexistent-tl/d\377e"}}' > "$T/raw.json"
  run "$T/raw.json" NO_COLOR=1
  cp "$T/o" "$T/o.keep"
  ok "raw invalid UTF-8 -> valid output" outclean "$T/o.keep"
  eq "raw invalid UTF-8 rc" "$rc" 0

  # --- the path handed to git [B2]
  for f in path-newline path-relative path-dash path-missing path-empty; do
    resetgit
    run "$FX/$f.json" NO_COLOR=1 PATH="$T/fakebin:$PATH" TL_GITLOG="$T/gitlog" TL_GIT_RC=0 TL_GIT_OUT=EVILBRANCH
    cp "$T/o" "$T/o.keep"
    eq "$f rc" "$rc" 0
    ok "$f: git never started" nogit
    ok "$f output clean" outclean "$T/o.keep"
    eq "$f one line" "$(nlines)" 1
    case $(line 1) in *EVILBRANCH*) fail "$f: a branch was shown" ;; *) pass ;; esac
  done
  # absolute paths that exist but hold a control, format or separator character
  for nm in 'a\n]8;;x\033\\' 'a\033b' 'a\342\200\256b' 'a\342\200\213b' 'a\357\273\277b' 'a\302\233b' 'a\342\200\250b'; do
    hd="$T/cwd/$(printf "$nm")"
    mkdir -p "$hd" || fail "cannot create dir $nm"
    jq -n --arg d "$hd" '{model: {display_name: "M"}, workspace: {current_dir: $d}}' > "$T/hd.json"
    resetgit
    run "$T/hd.json" NO_COLOR=1 PATH="$T/fakebin:$PATH" TL_GITLOG="$T/gitlog" TL_GIT_RC=0 TL_GIT_OUT=EVILBRANCH
    cp "$T/o" "$T/o.keep"
    ok "hostile dir name $nm: git never started" nogit
    ok "hostile dir name $nm: output clean" outclean "$T/o.keep"
    eq "hostile dir name $nm: one line" "$(nlines)" 1
  done
  # control: the same kind of directory with a plain name does reach git
  mkdir -p "$T/cwd/plain" && jq -n --arg d "$T/cwd/plain" '{model: {display_name: "M"}, workspace: {current_dir: $d}}' > "$T/hd.json"
  resetgit
  run "$T/hd.json" NO_COLOR=1 PATH="$T/fakebin:$PATH" TL_GITLOG="$T/gitlog" TL_GIT_RC=0 TL_GIT_OUT=okbranch
  eq "plain dir name: git called, branch shown" "$(line 1)" '[M] plain git:(okbranch)'
  gitrun "$(cat "$FX/path-relative.json")" 0 EVILBRANCH; eq "relative line" "$(line 1)" '[M] dir'
  gitrun "$(cat "$FX/path-dash.json")" 0 EVILBRANCH; eq "dash line" "$(line 1)" '[M] -x'
  gitrun "$(cat "$FX/path-missing.json")" 0 EVILBRANCH; eq "missing line" "$(line 1)" '[M] x'
  gitrun "$(cat "$FX/path-empty.json")" 0 EVILBRANCH; eq "empty line" "$(line 1)" '[?] ?'
  gitrun "$(cat "$FX/path-newline.json")" 0 EVILBRANCH; eq "newline line" "$(line 1)" '[M] a]8;;x\'
  # empty current_dir falls back to cwd, folder and git alike
  gitrun "$(cat "$FX/path-empty-cwd.json")" 0 fakebranch
  eq "empty current_dir -> cwd folder" "$(line 1)" '[?] tmp git:(fakebranch)'
  eq "empty current_dir -> git -C /tmp" "$(sed -n 1p "$T/gitlog")" '-C /tmp symbolic-ref --short -q HEAD'
  # control: a valid path does reach git, as the quoted -C argument, and rev-parse only on exactly 1
  gitrun "$(cat "$FX/path-tmp.json")" 0 fakebranch
  eq "valid path -> git called" "$(cat "$T/gitlog")" '-C /tmp symbolic-ref --short -q HEAD'
  eq "valid path -> branch shown" "$(line 1)" '[M] tmp git:(fakebranch)'
  gitrun "$(cat "$FX/path-tmp.json")" 1 detachedsha
  eq "rc 1 -> rev-parse runs" "$(cat "$T/gitlog")" '-C /tmp symbolic-ref --short -q HEAD
-C /tmp rev-parse --short HEAD'
  eq "rc 1 -> sha shown" "$(line 1)" '[M] tmp git:(detachedsha)'
  for g in 2 128 127 143; do
    gitrun "$(cat "$FX/path-tmp.json")" "$g" other
    eq "rc $g -> rev-parse not run" "$(cat "$T/gitlog")" '-C /tmp symbolic-ref --short -q HEAD'
    eq "rc $g -> no git part" "$(line 1)" '[M] tmp'
  done
  gitrun "$(cat "$FX/path-missing.json")" 1 other
  ok "missing dir -> git never started (no rev-parse)" nogit
  eq "missing dir -> no git part" "$(line 1)" '[M] x'
  gitrun "$(cat "$FX/path-tmp.json")" 0 "$(printf 'a\033]8;;x\007b')"
  eq "branch from git is sanitised" "$(line 1)" '[M] tmp git:(a]8;;xb)'
  for w in status diff log; do
    case $(cat "$T/gitlog") in *" $w"*) fail "git $w was run" ;; *) pass ;; esac
  done

  # --- branch names with hostile characters [B3, B7] (real git)
  git init -q "$S/br" || fail "git init"
  printf '{"workspace":{"current_dir":"%s"}}' "$S/br" > "$S/br.json"
  git -C "$S/br" symbolic-ref HEAD refs/heads/main
  run "$S/br.json" NO_COLOR=1
  eq "branch control (plain name)" "$(line 1)" '[?] br git:(main)'
  for pair in 'a\302\233b:ab' 'a\342\200\256b:ab' 'a\342\200\213b:ab' 'a\357\273\277b:ab' 'a\233b:a'; do
    name=$(printf "${pair%%:*}")
    git -C "$S/br" symbolic-ref HEAD "refs/heads/$name" || fail "cannot create branch $pair"
    run "$S/br.json" NO_COLOR=1
    cp "$T/o" "$T/o.keep"
    ok "branch $pair clean" outclean "$T/o.keep"
    case ${pair#*:} in
      ab) eq "branch $pair" "$(line 1)" '[?] br git:(ab)' ;;
      *) case $(line 1) in '[?] br git:(a'*'b)') pass ;; *) fail "branch $pair: [$(line 1)]" ;; esac ;;
    esac
  done
  git init -q "$S/det" && git -C "$S/det" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m x \
    && git -C "$S/det" checkout -q --detach
  printf '{"workspace":{"current_dir":"%s"}}' "$S/det" > "$S/det.json"
  run "$S/det.json" NO_COLOR=1
  case $(line 1) in '[?] det git:('[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*')') pass ;; *) fail "detached HEAD: [$(line 1)]" ;; esac

  # --- the hang [B4, D1]: HEAD is a FIFO; tinyline must finish by itself in under 2 s, git gone
  sleep 4 &
  ctl=$!
  if pgrep -f 'sleep 4' > /dev/null; then pass; else fail "control: pgrep -f finds a running process"; fi
  kill "$ctl" 2> /dev/null
  rm -f "$T/hang.done" "$T/hang.out"
  ( "$TLSH" "$TL" < "$T/hang.json" > "$T/hang.out" 2> /dev/null; echo $? > "$T/hang.done" ) &
  hp=$!
  i=0
  while [ ! -f "$T/hang.done" ] && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
  if [ -f "$T/hang.done" ]; then
    pass
    eq "hang: exit status" "$(cat "$T/hang.done")" 0
    eq "hang: line 1" "$(sed -n 1p "$T/hang.out")" '[?] hang'
  else
    fail "hang: tinyline still running after 2 s"
    for c in $(pgrep -P "$hp"); do kill "$c" 2> /dev/null; done
    kill "$hp" 2> /dev/null
  fi
  if pgrep -f "git -C $T/hang" > /dev/null; then fail "hang: a git process is left"; else pass; fi
  exec 3<>"$T/hang/.git/HEAD"; exec 3>&-   # let any stuck git go
  sleep 1.2                                 # the watchdog's own sleep ends

  # --- writes nothing [B7]: .git/index keeps its mtime; a plain `git status` does change it
  git -c init.defaultBranch=master init -q "$S/nw" && echo a > "$S/nw/f" && git -C "$S/nw" add f \
    && git -C "$S/nw" -c user.name=t -c user.email=t@example.invalid commit -q -m x
  touch "$S/nw/f"
  sleep 1.1
  touch "$T/marker"
  printf '{"workspace":{"current_dir":"%s"}}' "$S/nw" > "$S/nw.json"
  run "$S/nw.json" NO_COLOR=1
  eq "no-writes line 1" "$(line 1)" '[?] nw git:(master)'""
  eq "no-writes: index mtime unchanged" "$(find "$S/nw/.git/index" -newer "$T/marker")" ''
  git -C "$S/nw" status > /dev/null 2>&1
  eq "no-writes control: git status changes it" "$(find "$S/nw/.git/index" -newer "$T/marker")" "$S/nw/.git/index"

  # --- missing tools
  run "$FX/owner.json" PATH="$T/nojq" NO_COLOR=1
  eq "no jq: output" "$(cat "$T/o")" 'tinyline: jq not found'
  eq "no jq: rc" "$rc" 0
  run "$FX/path-tmp.json" PATH="$T/nogit" NO_COLOR=1
  eq "no git: line 1" "$(line 1)" '[M] tmp'
  eq "no git: rc" "$rc" 0
}

for sh in /bin/sh /bin/dash; do
  [ -x "$sh" ] || continue
  run_all "$sh"
done

echo "passed: $np, failed: $nf"
[ "$nf" -eq 0 ]
