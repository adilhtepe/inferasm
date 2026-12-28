#!/bin/bash
# Sets up a local chat on an Intel Mac with macOS 10.14: inferasm, a second engine with a
# small model that is fast enough there, and Open WebUI.  No sudo; everything is in one
# folder of the home directory, and two launch agents start it at login.
#
#     bash install.sh                 set everything up; run again to go on after a break
#     ~/q4asm-mac/q4mac status        the same script, installed: see "help"
#
# Until D107 the program was q4asm.  The folder, the command q4mac and the two launch agents
# keep the names they got then, so that a Mac that has the kit keeps its folder, its models
# and its agents; the word q4asm is still taken where inferasm is meant (now_name).
# Written for the bash 3.2 and the BSD tools of macOS 10.14.  See README.md.
set -u
export LC_ALL=C                         # a point in numbers, whatever the system's language
umask 077

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
# The installed script belongs to the folder it is in.
if [ -z "${Q4MAC_ROOT:-}" ] && [ -f "$HERE/.q4mac" ]; then Q4MAC_ROOT=$HERE; fi
ROOT=${Q4MAC_ROOT:-$HOME/q4asm-mac}
CONFIG=$ROOT/config
LOGS=$ROOT/logs
PY=$ROOT/python/bin/python3
AGENTS=$HOME/Library/LaunchAgents
ENGINE_LABEL=local.q4asm.engine
WEBUI_LABEL=local.q4asm.webui
KIT_FILES="install.sh fetch.py chat_check.py webui.py re2.py webui.lock models.txt README.md"
ORDER="gemma gemma-q3 qwen2b qwen08b"    # by the quality of the answers
# The first 16 digits of the SHA-256 of what inferasm's Linux build prints.
INFERASM_EXP_SUM=2488cfb0f3935d8b
INFERASM_LIST_SUM=aacc9d2c15bca941

# What a config file may change.
ENGINE=gemma                            # a name of models.txt
THREADS=4
ENGINE_PORT=18189
WEBUI_PORT=18080
MIN_SPEED=16                            # tokens per second an engine must give here
AUTOSTART=true

say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
ge()   { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }

# At every end of the script, also after Ctrl-C: no measured engine is left running, and a
# "use" that did not come to its end goes back to the engine there was.
BENCH_PID=
BACK=
cleanup() {
    local status=$?
    trap - EXIT
    [ -z "$BENCH_PID" ] || kill "$BENCH_PID" 2>/dev/null
    if [ -n "$BACK" ]; then
        warn "going back to ${BACK% *}"
        stop_agent "$ENGINE_LABEL"
        ENGINE=${BACK% *}; THREADS=${BACK#* }
        save_config; write_agent "$ENGINE_LABEL" _engine; start_agent "$ENGINE_LABEL"
    fi
    exit "$status"
}

# The name of the program's set of models.txt was q4asm until D107.  A command line may
# still say it, and the config file of an installation of then holds it where that engine
# was chosen: both mean inferasm.
now_name() { if [ "$1" = q4asm ]; then printf 'inferasm\n'; else printf '%s\n' "$1"; fi; }

load_config() { [ ! -f "$CONFIG" ] || . "$CONFIG"; ENGINE=$(now_name "$ENGINE"); }
save_config() {
    {
        printf 'ENGINE=%s\nTHREADS=%s\nENGINE_PORT=%s\nWEBUI_PORT=%s\n' \
            "$ENGINE" "$THREADS" "$ENGINE_PORT" "$WEBUI_PORT"
        printf 'MIN_SPEED=%s\nAUTOSTART=%s\n' "$MIN_SPEED" "$AUTOSTART"
    } > "$CONFIG.new" && mv "$CONFIG.new" "$CONFIG" || die "cannot write $CONFIG"
}

# ---- the machine --------------------------------------------------------------------

free_mb() { df -kP "$HOME" | awk 'NR == 2 { print int($4 / 1024) }'; }

check_machine() {
    local v major minor mem
    [ "$(uname -s)" = Darwin ] || die "this script is for macOS"
    [ "$(uname -m)" = x86_64 ] || die "this kit is for Intel Macs, not $(uname -m)"
    [ "$(id -u)" != 0 ] || die "run it as yourself, without sudo"
    case $ROOT in
        *[!A-Za-z0-9_./\ -]*) die "the folder $ROOT has characters that a launch agent's file cannot take; set Q4MAC_ROOT" ;;
    esac
    v=$(sw_vers -productVersion); major=${v%%.*}; minor=${v#*.}; minor=${minor%%.*}
    if [ "$major" -eq 10 ] && [ "$minor" -lt 14 ]; then die "macOS $v is older than 10.14"; fi
    [ "$major.$minor" = 10.14 ] || warn "the kit was made for macOS 10.14; this is $v"
    [ "$(sysctl -n hw.optional.avx2_0 2>/dev/null)" = 1 ] &&
        [ "$(sysctl -n hw.optional.fma 2>/dev/null)" = 1 ] ||
        die "the processor has no AVX2 and FMA"
    mem=$(( $(sysctl -n hw.memsize) / 1048576 ))
    [ "$mem" -ge 7000 ] || die "$mem MiB of memory; 8 GB are needed"
    say "macOS $v, $(sysctl -n machdep.cpu.brand_string 2>/dev/null), $mem MiB of memory"
    say "$(free_mb) MiB free on the disk of $HOME"
}

# ---- the kit's files ------------------------------------------------------------------

copy_kit() {
    local f
    mkdir -p "$ROOT/bin" "$ROOT/models" "$ROOT/webui-data" "$LOGS" || die "cannot create $ROOT"
    chmod 700 "$ROOT"
    if [ "$HERE" = "$(cd "$ROOT" && pwd -P)" ]; then
        say "running from $ROOT: the installed files stay"
        return
    fi
    say "checking the kit's files"
    (cd "$HERE" && shasum -a 256 -c SHA256SUMS > /dev/null) ||
        die "a file of the kit is damaged or missing; copy the kit again"
    # models.txt comes last, right behind q4mac: the agents of an installation that is
    # there may start q4mac at any moment, and an older q4mac does not find the engine it
    # has stored in a newer models.txt (the sets were named anew with D107), nor a newer
    # one in an older.  The two are put in place one after the other, when all they name
    # is there.
    for f in $KIT_FILES; do
        [ "$f" = models.txt ] && continue
        cp "$HERE/$f" "$ROOT/$f.new" && mv "$ROOT/$f.new" "$ROOT/$f" || die "cannot copy $f"
    done
    # (bin/q4asm of an installation of before D107 stays where it is and is not used)
    for f in inferasm llama-server; do
        cp "$HERE/bin/$f" "$ROOT/bin/$f.new" && chmod 755 "$ROOT/bin/$f.new" &&
            mv "$ROOT/bin/$f.new" "$ROOT/bin/$f" || die "cannot copy bin/$f"
    done
    cp "$HERE/python.tar.gz" "$ROOT/python.tar.gz" || die "cannot copy python.tar.gz"
    cp "$ROOT/install.sh" "$ROOT/q4mac.new" && chmod 755 "$ROOT/q4mac.new" &&
        cp "$HERE/models.txt" "$ROOT/models.txt.new" || die "cannot copy q4mac and models.txt"
    mv "$ROOT/q4mac.new" "$ROOT/q4mac" && mv "$ROOT/models.txt.new" "$ROOT/models.txt" ||
        die "cannot write $ROOT/q4mac and models.txt"
    : > "$ROOT/.q4mac"                  # uninstall takes a folder with this file only
    # A file that came through a browser or AirDrop is quarantined.
    xattr -dr com.apple.quarantine "$ROOT" 2>/dev/null
    say "installed in $ROOT"
}

# The first start of each program: a loader that refuses one is found here, with its message.
check_programs() {
    local out sum
    out=$("$ROOT/bin/llama-server" --version 2>&1) ||
        die "llama-server does not run on this system: $out"
    say "llama-server: $(printf '%s\n' "$out" | grep -m 1 version)"
    if out=$("$ROOT/bin/inferasm" version 2>&1); then
        say "$out"
        "$ROOT/bin/inferasm" env | grep -E '^(processor|kernels|memory):' || warn "inferasm env failed"
        sum=$(INFERASM_ISA=avx2 "$ROOT/bin/inferasm" test-exp | shasum -a 256 | cut -c1-16)
        if [ "$sum" = "$INFERASM_EXP_SUM" ]; then say "inferasm: its arithmetic test gives the bytes of the Linux build"
        else warn "inferasm test-exp gives $sum, not $INFERASM_EXP_SUM: do not use inferasm here"; fi
    else
        warn "inferasm does not run here; the chat does not need it.  Its message: $out"
    fi
}

# ---- Python and Open WebUI ------------------------------------------------------------

install_python() {
    local want
    want=$(shasum -a 256 < "$ROOT/webui.lock" | cut -c1-64)
    if [ "$(cat "$ROOT/python/.q4mac-lock" 2>/dev/null)" = "$want" ]; then
        say "Python and Open WebUI are installed"
        return
    fi
    # Always from the beginning: pip takes a package it was interrupted in for a whole one.
    rm -rf "${ROOT:?}/python.new" "${ROOT:?}/python"
    mkdir "$ROOT/python.new" || die "cannot create $ROOT/python.new"
    tar -xzf "$ROOT/python.tar.gz" -C "$ROOT/python.new" || die "cannot unpack Python"
    mv "$ROOT/python.new/python" "$ROOT/python" && rmdir "$ROOT/python.new" || die "cannot put Python in place"
    "$PY" -I -c 'import ssl, sqlite3, ctypes' || die "Python does not run on this system"
    say "downloading and installing Open WebUI (about 220 MB, some minutes)"
    # Every package has its checksum in webui.lock; pip's own list of authorities is used,
    # not the system's of 2018.
    "$PY" -I -m pip install --use-deprecated=legacy-certs --disable-pip-version-check --no-cache-dir \
        --quiet --no-deps --require-hashes --only-binary :all: -r "$ROOT/webui.lock" ||
        die "Open WebUI could not be installed; run the script again to go on"
    # google-re2 has no package for macOS 10.14; one file of Open WebUI imports it.
    cp "$ROOT/re2.py" "$("$PY" -I -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')/re2.py" ||
        die "cannot copy re2.py"
    # The packages with compiled parts: one the system's loader refuses is named here.
    "$PY" -I -c 'import open_webui, re2, numpy, lxml.etree, PIL.Image, cryptography.fernet, pydantic_core
import tiktoken, aiohttp, uvloop, httptools, bcrypt, yaml, fastapi, uvicorn, sqlalchemy' ||
        die "Open WebUI is installed, but a part of it does not run on this system (see above)"
    printf '%s\n' "$want" > "$ROOT/python/.q4mac-lock"
    say "Open WebUI is installed"
}

# ---- models ---------------------------------------------------------------------------

model_lines() { awk -F'|' -v n="$1" '!/^#/ && $1 == n' "$ROOT/models.txt"; }
model_files() { model_lines "$1" | cut -d'|' -f2; }
model_known() { [ -n "$(model_lines "$1")" ]; }
model_names() { awk -F'|' '!/^#/ && NF > 1 && !seen[$1]++ { print $1 }' "$ROOT/models.txt"; }

model_ready() {                         # every file is here and was checked
    local f
    for f in $(model_files "$1"); do
        [ -f "$ROOT/models/$f" ] && [ -f "$ROOT/models/$f.ok" ] || return 1
    done
}

get_model() {
    local name=$1 need have free file size sum url note
    model_known "$name" || die "no model $name; there are: $(model_names | tr '\n' ' ')"
    if ! model_ready "$name"; then      # 3000 MiB are left to the system
        need=$(model_lines "$name" | awk -F'|' '{ s += $3 } END { print int(s / 1048576) + 3000 }')
        have=$(for file in $(model_files "$name"); do
                   cat "$ROOT/models/$file" "$ROOT/models/$file.part" 2>/dev/null | wc -c
               done | awk '{ s += $1 } END { print int(s / 1048576) }')
        free=$(free_mb)
        [ $((free + have)) -ge "$need" ] ||
            { warn "$name needs $((need - have)) MiB free on the disk; $free are free"; return 1; }
    fi
    while IFS='|' read -r name file size sum url note; do
        say "$name ($note): $file"
        "$PY" -I "$ROOT/fetch.py" "$url" "$size" "$sum" "$ROOT/models/$file" < /dev/null || return 1
    done <<LINES
$(model_lines "$name")
LINES
}

# Tokens per second of a model as the chat gets them: the engine itself answers two questions,
# with one thread for each core, then with one for each hardware thread.  Sets SPEED and
# THREADS to the better pair.
bench_model() {
    local name=$1 port=$((ENGINE_PORT + 2)) cores all t s i log=$LOGS/bench-$1.log
    port_free "$port" || { warn "another program uses port $port"; return 1; }
    cores=$(sysctl -n hw.physicalcpu); all=$(sysctl -n hw.logicalcpu)
    [ "$all" != "$cores" ] || all=
    say "measuring $name on this machine (some minutes; leave the machine alone)"
    SPEED=0
    for t in $cores $all; do
        (serve_model "$name" "$port" "$t") > "$log" 2>&1 &
        BENCH_PID=$!
        i=0
        while ! healthy "$port" && kill -0 "$BENCH_PID" 2>/dev/null && [ "$i" -lt 300 ]; do sleep 1; i=$((i + 1)); done
        s=$("$PY" -I -X utf8 "$ROOT/chat_check.py" speed "$port" "$name")
        kill "$BENCH_PID" 2>/dev/null; wait "$BENCH_PID" 2>/dev/null
        BENCH_PID=
        case $s in ''|*[!0-9.]*) tail -n 8 "$log" >&2; warn "$name does not run: ${s:-no answer}"; return 1 ;; esac
        say "   $t threads: $s tokens/s"
        if ge "$SPEED" "$s"; then :; else SPEED=$s; THREADS=$t; fi
    done
    { grep -v "^$name " "$ROOT/speeds" 2>/dev/null; printf '%s %s %s\n' "$name" "$SPEED" "$THREADS"; } > "$ROOT/speeds.new"
    mv "$ROOT/speeds.new" "$ROOT/speeds"
}

# The first model of the list that is fast enough here.  One that is too slow stays on the
# disk for "q4mac use".  Sets ENGINE and THREADS.
choose_model() {
    local name best= bestspeed=0 bestthreads=4 a
    port_free $((ENGINE_PORT + 2)) ||
        die "another program uses port $((ENGINE_PORT + 2)); end it and run the script again"
    for name in $1; do
        if get_model "$name" && bench_model "$name"; then
            if ge "$SPEED" "$MIN_SPEED"; then
                say "$name gives $SPEED tokens/s: at least $MIN_SPEED, taken"
                ENGINE=$name
                return
            fi
            warn "$name gives $SPEED tokens/s, less than $MIN_SPEED"
            if ge "$SPEED" "$bestspeed"; then best=$name; bestspeed=$SPEED; bestthreads=$THREADS; fi
            if [ "$name" = gemma ] && [ "$1" = "$ORDER" ] && [ -t 0 ]; then
                say "The faster models make far more mistakes.  k and Enter keeps gemma at $SPEED tokens/s;"
                while read -r -t 1 a; do :; done        # what was typed during the measurement
                printf 'Enter alone goes on to them: '; read -r a
                [ "$a" != k ] || break
            fi
        else
            warn "$name cannot be used now"
        fi
    done
    [ -n "$best" ] || die "no model could be used; run the script again to go on"
    [ "$1" != "$ORDER" ] || [ "$best" = gemma ] || warn "no model of the list reaches $MIN_SPEED tokens/s; the fastest is taken"
    ENGINE=$best THREADS=$bestthreads
}

# An installation that is run again keeps the engine that was chosen.
keep_model() {
    say "the engine stays $ENGINE (--model auto chooses again)"
    get_model "$ENGINE" || die "$ENGINE is not complete; run the script again to go on"
}

# ---- the two services -------------------------------------------------------------------

rotate() { [ ! -f "$1" ] || [ "$(wc -c < "$1")" -lt 5000000 ] || mv -f "$1" "$1.old"; }

serve_model() {                         # name, port, threads: becomes the engine
    local first second
    first=$ROOT/models/$(model_files "$1" | sed -n 1p)
    if [ "$1" = inferasm ]; then
        second=$ROOT/models/$(model_files "$1" | sed -n 2p)
        exec "$ROOT/bin/inferasm" -t "$3" serve "$2" "$first" "$second"
    fi
    # After half an hour without a request the model leaves the memory; the next request
    # loads it again.
    exec "$ROOT/bin/llama-server" -m "$first" --alias "$1" --host 127.0.0.1 --port "$2" -t "$3" \
        -c 16384 -np 1 --reasoning off --temp 0.7 --cache-ram 512 --ctx-checkpoints 4 \
        --cors-origins localhost --offline --sleep-idle-seconds 1800
}

run_engine() {                          # called by launchd
    load_config
    rotate "$LOGS/engine.log"; exec >> "$LOGS/engine.log" 2>&1
    serve_model "$ENGINE" "$ENGINE_PORT" "$THREADS"
}

run_webui() {                           # called by launchd
    local log=$LOGS/webui.log
    load_config
    rotate "$log"; exec >> "$log" 2>&1
    cd "$ROOT/webui-data" || exit 1
    [ -s "$ROOT/webui-key" ] || "$PY" -I -c 'import secrets; print(secrets.token_hex(32))' > "$ROOT/webui-key"
    export WEBUI_SECRET_KEY="$(cat "$ROOT/webui-key")" DATA_DIR="$ROOT/webui-data"
    export OPENAI_API_BASE_URL="http://127.0.0.1:$ENGINE_PORT/v1" OPENAI_API_KEY=local ENABLE_OLLAMA_API=False
    export CORS_ALLOW_ORIGIN="http://127.0.0.1:$WEBUI_PORT;http://localhost:$WEBUI_PORT"
    # One person on one machine: no login.  Only what a slow engine can bear: no second
    # request for a title, tags or follow-up questions, no list of tools in every prompt.
    export USE_SLIM_DOCKER=true WEBUI_AUTH=False ENABLE_PERSISTENT_CONFIG=False OFFLINE_MODE=true
    export ENABLE_PLUGINS=False BYPASS_EMBEDDING_AND_RETRIEVAL=True ENABLE_COMMUNITY_SHARING=False
    export ENABLE_TITLE_GENERATION=False ENABLE_TAGS_GENERATION=False ENABLE_FOLLOW_UP_GENERATION=False
    export ENABLE_VERSION_UPDATE_CHECK=False ANONYMIZED_TELEMETRY=False DO_NOT_TRACK=true SCARF_NO_ANALYTICS=true
    export AIOHTTP_CLIENT_TIMEOUT=3600
    # The engine holds 16,384 tokens; before a chat is that long its older part is summarized.
    export ENABLE_CONTEXT_COMPACTION=True CONTEXT_COMPACTION_TOKEN_THRESHOLD=11000
    export DEFAULT_MODEL_PARAMS='{"function_calling":"legacy"}'
    export DEFAULT_MODEL_METADATA='{"capabilities":{"builtin_tools":false}}'
    # Settings of your own, as "export NAME=value"; those of the admin panel end with a restart.
    [ ! -f "$ROOT/webui.env" ] || . "$ROOT/webui.env"
    exec "$PY" -I -X utf8 "$ROOT/webui.py" "$WEBUI_PORT"
}

# Launchd starts every agent of ~/Library/LaunchAgents at login, whatever RunAtLoad says
# (KeepAlive with SuccessfulExit implies it): with --no-autostart the files are elsewhere.
agent_file() {                          # label
    if [ "$AUTOSTART" = true ]; then printf '%s\n' "$AGENTS/$1.plist"; else printf '%s\n' "$ROOT/agents/$1.plist"; fi
}

write_agent() {                         # label, the script's command
    local file
    mkdir -p "$AGENTS" "$ROOT/agents" || die "cannot create $AGENTS"
    rm -f "${AGENTS:?}/${1:?}.plist" "${ROOT:?}/agents/${1:?}.plist"
    file=$(agent_file "$1")
    # Without ProcessType macOS may hold back the processor and the disk of an agent.
    cat > "$file" <<PLIST || die "cannot write $file"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$1</string>
    <key>ProgramArguments</key>
    <array><string>/bin/bash</string><string>$ROOT/q4mac</string><string>$2</string></array>
    <key>EnvironmentVariables</key>
    <dict><key>Q4MAC_ROOT</key><string>$ROOT</string></dict>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>ThrottleInterval</key><integer>15</integer>
    <key>ExitTimeOut</key><integer>10</integer>
    <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
    chmod 644 "$file"
}

agent_loaded() { launchctl print "gui/$(id -u)/$1" > /dev/null 2>&1; }

stop_agent() {
    local i
    agent_loaded "$1" || return 0
    launchctl bootout "gui/$(id -u)/$1" > /dev/null 2>&1
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        agent_loaded "$1" || return 0
        sleep 1
    done
    warn "$1 does not stop"; return 1
}

start_agent() {
    local i
    for i in 1 2 3; do
        agent_loaded "$1" || launchctl bootstrap "gui/$(id -u)" "$(agent_file "$1")" 2>/dev/null
        if agent_loaded "$1"; then launchctl kickstart "gui/$(id -u)/$1" > /dev/null 2>&1; return 0; fi
        sleep 2                         # just after a bootout launchd may refuse
    done
    die "launchd does not start $1; run this in a Terminal window of the logged-in user, not over ssh"
}

healthy() { curl -s -m 3 --noproxy '*' "http://127.0.0.1:$1/health" 2>/dev/null | grep -q -E 'ok|true'; }

wait_health() {                         # name, port, seconds, log
    local i=0
    while ! healthy "$2"; do
        i=$((i + 1))
        [ "$i" -lt "$3" ] || { tail -n 15 "$4" >&2; die "$1 does not answer after $3 s; its log is $4"; }
        sleep 1
    done
    say "$1 answers on http://127.0.0.1:$2"
}

port_free() {
    "$PY" -I -c 'import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1])))' "$1" 2>/dev/null
}

start_all() {
    [ -f "$CONFIG" ] || die "not installed yet"
    agent_loaded "$ENGINE_LABEL" || port_free "$ENGINE_PORT" ||
        die "another program uses port $ENGINE_PORT; change ENGINE_PORT in $CONFIG"
    agent_loaded "$WEBUI_LABEL" || port_free "$WEBUI_PORT" ||
        die "another program uses port $WEBUI_PORT; change WEBUI_PORT in $CONFIG"
    write_agent "$ENGINE_LABEL" _engine
    write_agent "$WEBUI_LABEL" _webui
    start_agent "$ENGINE_LABEL"
    start_agent "$WEBUI_LABEL"
    wait_health "the engine ($ENGINE)" "$ENGINE_PORT" 400 "$LOGS/engine.log"
    wait_health "Open WebUI" "$WEBUI_PORT" 400 "$LOGS/webui.log"
}

stop_all() { stop_agent "$WEBUI_LABEL" && stop_agent "$ENGINE_LABEL"; }

chat_check() { "$PY" -I -X utf8 "$ROOT/chat_check.py" chat "$ENGINE_PORT" "$WEBUI_PORT" "$ENGINE" "$MIN_SPEED"; }

# ---- the browser -----------------------------------------------------------------------

# Safari 14, the last one of macOS 10.14, cannot run Open WebUI's page.
FIREFOX_URL=https://releases.mozilla.org/pub/firefox/releases/115.47.0esr/mac/tr/Firefox%20115.47.0esr.dmg
FIREFOX_SIZE=136086527
FIREFOX_SUM=f518808660819a8410c0245be28e3ee0d9c5f3f14eb77d08a3d5ce8fac6eb103

find_browser() {                        # sets BROWSER
    local dir app least v
    for dir in /Applications "$HOME/Applications"; do
        for app in "Google Chrome:112" "Firefox:115" "Microsoft Edge:112" "Chromium:112"; do
            least=${app#*:}; app="$dir/${app%:*}.app"
            [ -d "$app" ] || continue
            v=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null)
            [ "${v%%.*}" -ge "$least" ] 2>/dev/null && { BROWSER=$app; return 0; }
        done
    done
    return 1
}

install_firefox() {
    local dmg=$ROOT/firefox.dmg mnt=$ROOT/firefox.mnt ok=
    if [ -e "$HOME/Applications/Firefox.app" ]; then
        warn "$HOME/Applications/Firefox.app is too old; update it"; return 1
    fi
    say "no browser that can show Open WebUI; installing Firefox ESR 115 (Turkish) in $HOME/Applications"
    "$PY" -I "$ROOT/fetch.py" "$FIREFOX_URL" "$FIREFOX_SIZE" "$FIREFOX_SUM" "$dmg" || return 1
    hdiutil detach -quiet "$mnt" 2>/dev/null        # left by a run that was interrupted
    mkdir -p "$mnt" "$HOME/Applications"
    rm -rf "${HOME:?}/Applications/Firefox.app.new"
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mnt" "$dmg" || return 1
    ditto "$mnt/Firefox.app" "$HOME/Applications/Firefox.app.new" &&
        mv "$HOME/Applications/Firefox.app.new" "$HOME/Applications/Firefox.app" && ok=1
    hdiutil detach -quiet "$mnt"; rmdir "$mnt" 2>/dev/null
    [ -n "$ok" ] || return 1
    rm -f "${dmg:?}" "${dmg:?}.ok"
    BROWSER=$HOME/Applications/Firefox.app
}

open_page() {
    BROWSER=
    find_browser || install_firefox || {
        warn "open http://127.0.0.1:$WEBUI_PORT in Chrome 112 or Firefox 115, or newer; Safari cannot show it"
        return 0
    }
    say "opening http://127.0.0.1:$WEBUI_PORT in $BROWSER"
    open -a "$BROWSER" "http://127.0.0.1:$WEBUI_PORT" || warn "open the address yourself"
}

# ---- the commands ----------------------------------------------------------------------

cmd_install() {
    local browser=1 order=
    load_config
    while [ $# -gt 0 ]; do
        case $1 in
            --min) [ $# -ge 2 ] || die "--min needs a number"; MIN_SPEED=$2; shift
                   case $MIN_SPEED in ''|*[!0-9.]*) die "--min needs a number" ;; esac ;;
            --model) [ $# -ge 2 ] || die "--model needs a name"; order=$2; shift ;;
            --no-autostart) AUTOSTART=false ;;
            --no-browser) browser= ;;
            *) die "unknown option $1; see \"help\"" ;;
        esac
        shift
    done
    case $order in
        '') [ -f "$CONFIG" ] || order=$ORDER ;;
        auto) order=$ORDER ;;
    esac
    order=$(now_name "$order")
    [ "$order" != inferasm ] || die "install first, then: $ROOT/q4mac use inferasm"
    step "1/7 The machine";              check_machine
    if command -v caffeinate > /dev/null; then caffeinate -i -w $$ & fi     # no sleep meanwhile
    [ -f "$CONFIG" ] || [ "$(free_mb)" -ge 8000 ] || die "8000 MiB of free disk are needed"
    step "2/7 The programs";             copy_kit; check_programs
    stop_all || exit 1                                                      # an earlier installation
    step "3/7 Python and Open WebUI";    install_python
    step "4/7 A model with at least $MIN_SPEED tokens/s"
    if [ -n "$order" ]; then choose_model "$order"; else keep_model; fi
    save_config
    step "5/7 The services";             start_all
    step "6/7 One question through all of it"
    chat_check || die "the chat does not work; the logs are in $LOGS"
    step "7/7 The page"
    [ -z "$browser" ] || open_page
    summary
}

summary() {
    local s
    say ""
    say "The chat:        http://127.0.0.1:$WEBUI_PORT   (no login: every account of this Mac can read it)"
    say "Its engine:      $ENGINE$(awk -v n="$ENGINE" '$1 == n { print ", " $2 " tokens/s measured, " $3 " threads" }' "$ROOT/speeds" 2>/dev/null)"
    s=$(awk -v n="$ENGINE" -v m="$MIN_SPEED" '$1 != n && $2 < m { printf "%s (%s) ", $1, $2 }' "$ROOT/speeds" 2>/dev/null)
    [ -z "$s" ] || say "Under $MIN_SPEED:        $s"
    case $ENGINE/$s in
        gemma/*) ;;
        *"gemma ("*)
            say "                 The answers of gemma are clearly better; to take it although it is"
            say "                 slower: $ROOT/q4mac use gemma" ;;
    esac
    say "Commands:        $ROOT/q4mac help"
}

cmd_use() {
    local name
    name=$(now_name "${1:-}")
    [ -n "$name" ] || die "use which? $(model_names | tr '\n' ' ')"
    [ -f "$CONFIG" ] || die "not installed yet"
    model_known "$name" || die "no model $name; there are: $(model_names | tr '\n' ' ')"
    if [ "$name" = inferasm ]; then
        say "inferasm's model has 36.2 GB and does not fit into 8 GB of memory: expect 3.5 to 6 tokens/s"
        say "at the most, and minutes until the first answer.  The download can be interrupted and gone on with."
    fi
    get_model "$name" || die "$name is not complete; run the command again to go on"
    BACK="$ENGINE $THREADS"             # also for the same engine: it is stopped now
    stop_agent "$ENGINE_LABEL" || exit 1
    if [ "$name" = inferasm ]; then try_inferasm; else bench_model "$name"; fi || die "$name does not work here"
    ENGINE=$name; save_config
    start_all
    chat_check || die "$name does not answer as it should"
    BACK=
    summary
}

# inferasm has never run on this kind of machine before: its parts one after the other, so
# that a failure names the part (docs/machines/mbp2019.md, T-MAC).
try_inferasm() {
    local q=$ROOT/bin/inferasm a b
    a=$ROOT/models/$(model_files inferasm | sed -n 1p); b=$ROOT/models/$(model_files inferasm | sed -n 2p)
    THREADS=$(sysctl -n hw.physicalcpu)
    say "-- inferasm env";                   "$q" env || return 1
    say "-- inferasm list";                  [ "$("$q" list "$a" "$b" | shasum -a 256 | cut -c1-16)" = "$INFERASM_LIST_SUM" ] || return 1
    say "-- inferasm tokenize";              "$q" tokenize "Merhaba dünya" "$a" "$b" || return 1
    say "-- inferasm gen, one thread";       "$q" -t 1 gen 8 "Merhaba" "$a" "$b" || return 1
    say "-- inferasm gen, $THREADS threads"; "$q" -t "$THREADS" gen 8 "Merhaba" "$a" "$b" || return 1
}

cmd_status() {
    local l
    [ -f "$CONFIG" ] || die "not installed yet"
    for l in "$ENGINE_LABEL:$ENGINE_PORT:engine ($ENGINE)" "$WEBUI_LABEL:$WEBUI_PORT:Open WebUI"; do
        set -- "${l%%:*}" "${l#*:}"
        if ! agent_loaded "$1"; then say "${2#*:}: stopped"
        elif healthy "${2%%:*}"; then say "${2#*:}: answers on port ${2%%:*}"
        else say "${2#*:}: started, does not answer yet"; fi
    done
    [ ! -s "$ROOT/speeds" ] || { say "measured here (tokens/s, threads):"; sed 's/^/   /' "$ROOT/speeds"; }
}

cmd_uninstall() {
    local a trash l
    [ -f "$ROOT/.q4mac" ] || die "$ROOT was not made by this script"
    trash=$HOME/.Trash/q4asm-mac-$(date +%Y%m%d-%H%M%S)
    say "This stops the chat and moves $ROOT, with the models and your chats, to the Trash."
    printf 'Type yes to go on: '; read -r a
    [ "$a" = yes ] || die "nothing was changed"
    stop_all || exit 1
    for l in "$ENGINE_LABEL" "$WEBUI_LABEL"; do
        [ ! -f "$AGENTS/$l.plist" ] || mv "$AGENTS/$l.plist" "$ROOT/agents/" || die "cannot move $AGENTS/$l.plist"
    done
    cd / && mkdir -p "$HOME/.Trash" && mv "$ROOT" "$trash" || die "cannot move $ROOT"
    say "moved to $trash; empty the Trash to free the disk"
}

cmd_help() {
    cat <<HELP
bash install.sh [install] [options]     set everything up, or go on after a break
    --min <tokens/s>      what the model must reach here (default 16)
    --model <name>        only this model; auto: choose again (a later run keeps the engine there is)
    --no-autostart        do not start at login
    --no-browser          do not open or install a browser
Installed as $ROOT/q4mac:
    status | start | stop | restart
    use <name>            another engine or model: $([ ! -f "$ROOT/models.txt" ] || model_names | tr '\n' ' ')
    bench [<name>]        measure a model that is on the disk
    check                 one question through the engine and through Open WebUI
    open                  the page
    uninstall             stop it and move everything to the Trash, chats too
HELP
}

main() {
    local c=${1:-}
    case $c in ''|--*) c=install ;; *) shift ;; esac
    case $c in _*) ;; *) trap cleanup EXIT; trap 'exit 130' INT; trap 'exit 129' HUP; trap 'exit 143' TERM ;; esac
    case $c in
        _engine) run_engine ;;                  # these two become the service
        _webui)  run_webui ;;
        install) cmd_install "$@" ;;
        help|-h) cmd_help ;;
        *)
            load_config
            [ -d "$ROOT" ] || die "not installed yet: bash install.sh"
            case $c in
                status)    cmd_status ;;
                start)     start_all ;;
                stop)      stop_all && say "stopped" ;;
                restart)   stop_all && start_all ;;
                use)       cmd_use "$@" ;;
                bench)
                    set -- "$(now_name "${1:-$ENGINE}")"
                    [ "$1" != inferasm ] || die "bench does not measure inferasm; use check"
                    model_ready "$1" || die "$1 is not on the disk"
                    ! healthy "$ENGINE_PORT" || say "the engine is running; for a clean number stop it first"
                    bench_model "$1" ;;
                check)     chat_check ;;
                open)      open_page ;;
                uninstall) cmd_uninstall ;;
                *)         die "unknown command $c; see \"help\"" ;;
            esac ;;
    esac
}
main "$@"
exit $?
