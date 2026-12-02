# Completion
autoload -Uz compinit
compinit

# Zsh Autosuggestions (existing)
source /usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh

# Starship Prompt
eval "$(starship init zsh)"

# Zsh Syntax Highlighting (must be last)
source /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh

# debug spinner mod
zmodload zsh/datetime

# ==================================================================================
# Alias mechanism
alias capture='grim -g "$(slurp)" - | wl-copy'

# Helper function to ensure local I/O files are always ready
_ensure_io_files() {
  for file in input.txt output.txt debug.txt; do
    [ -f "$file" ] || touch "$file"
  done
}

# Debug mode: catch as many errors as possible, complete error messages with line numbers
crun() {
  local exe="${1%.cpp}"
  g++ -std=c++23 -g -O1 -Wall -Wextra -Wshadow -Wconversion -Wfloat-equal \
      -DLOCAL -D_GLIBCXX_DEBUG -D_GLIBCXX_DEBUG_PEDANTIC \
      -fsanitize=address,undefined -fno-sanitize-recover=all \
      -fno-omit-frame-pointer \
      "$1" -o "$exe" && ./"$exe"
}

# Release mode: to measure actual execution time, without any checks
crel() {
  local exe="${1%.cpp}"
  g++ -std=c++23 -O2 -Wall -Wextra -Wshadow "$1" -o "$exe" && time ./"$exe"
}

run() {
  local exe="${1%.cpp}"
  if [ -f "$exe" ]; then
    ./"$exe"
  else
    echo "Error: Executable '$exe' file was not found!"
  fi
}

# ============================================================
#  USAGE: judge / rjudge / crunio / runio
# ============================================================
#
#  <cmd> <file.cpp> <-debug | -test> [time] [mem]
#
#  Legend:  <...> = required     [...] = optional
#
#  Commands:
#    judge   compile + run + check
#    rjudge  run + check          (skip compile)
#    crunio  compile + run        (no check)
#    runio   run only             (skip compile, no check)
#
#  Arguments (in this order):
#    <file.cpp>  (required) source file
#    <-debug>    (required, pick one mode) ASan + UBSan + _GLIBCXX_DEBUG,
#                binary: file_debug
#                Takes NO extra params (anything after is ignored).
#                Fixed limits: CRUNIO_DEBUG_TIME (10s), CRUNIO_DEBUG_MEM_MB (2048 MB)
#                Memory limit via cgroup (systemd-run), not ulimit -v.
#    <-test>     (required, pick one mode) fast build (-O2), binary: file
#                Accepts [time] and [mem].
#    [time]      (optional, -test only) time limit in seconds, integer (default: 1)
#    [mem]       (optional, -test only) memory limit in MB, integer    (default: 256)
#
#  Examples:
#    judge  sol.cpp -test            # 1s, 256 MB
#    judge  sol.cpp -test 2          # 2s, 256 MB
#    judge  sol.cpp -test 2 512      # 2s, 512 MB
#    judge  sol.cpp -debug           # ASan, 10s, 2048 MB
#    rjudge sol.cpp -test 2 512      # no recompile, run sol
#    rjudge sol.cpp -debug           # no recompile, run sol_debug
#
#  Notes:
#    - The mode is mandatory. 'judge sol.cpp' alone gives an error.
#    - -debug and -test use separate binaries, so they never overwrite
#      each other (file vs file_debug).
#    - rjudge/runio warn (yellow) if file.cpp is newer than the binary,
#      but still run it.
#    - [time] and [mem] must come AFTER the mode flag.
#    - Exit codes: 124 = TLE, 139/134/137 = RE/MLE, others = RE.
# ============================================================

# Fixed limits for -debug mode (ASan needs more memory & time)
CRUNIO_DEBUG_TIME=10      # seconds
CRUNIO_DEBUG_MEM_MB=2048  # MB

# ---------- Internal helpers ----------

# Parse: file.cpp [-debug | -test] [time] [mem]
# Sets: _R_SRC _R_EXE _R_MODE _R_TIME _R_MEM_MB
_cr_parse_args() {
  if [ -z "$1" ]; then
    echo "Usage: <cmd> <file.cpp> <-debug | -test> [time] [mem]"
    return 1
  fi

  _R_SRC="$1"
  _R_EXE="${1%.cpp}"
  shift

  # Mode is mandatory
  case "$1" in
    -debug) _R_MODE="debug" ;;
    -test)  _R_MODE="test" ;;
    "")
      echo "Error: Mode is required (-debug or -test)"
      return 1
      ;;
    *)
      echo "Error: Unknown mode '$1' (available: -debug, -test)"
      return 1
      ;;
  esac
  shift

  if [ "$_R_MODE" = "debug" ]; then
    if [ -n "$1" ]; then
      echo "\033[0;33mWarning: Debug mode ignores [time] and [mem] (fixed: ${CRUNIO_DEBUG_TIME}s, ${CRUNIO_DEBUG_MEM_MB} MB)\033[0m"
    fi
    # Extra params are ignored, fixed limits are used
    _R_EXE="${_R_EXE}_debug"
    _R_TIME="$CRUNIO_DEBUG_TIME"
    _R_MEM_MB="$CRUNIO_DEBUG_MEM_MB"
  else
    _R_TIME=1
    _R_MEM_MB=256

    if [ -n "$1" ]; then
      if [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]] && [[ "$1" =~ [1-9] ]]; then
        _R_TIME="$1"
      else
        echo "Error: Invalid time limit '$1' (seconds > 0, e.g. 2 or 2.5)"
        return 1
      fi
    fi

    if [ -n "$2" ]; then
      if [[ "$2" =~ ^[0-9]+$ ]] && [ "$2" -gt 0 ]; then
        _R_MEM_MB="$2"
      else
        echo "Error: Invalid memory limit '$2' (integer MB > 0, e.g. 256)"
        return 1
      fi
    fi
  fi

  return 0
}

# Run a command with an animated spinner + elapsed time.
# Captures the command's output and prints it AFTER the summary line.
# Usage: _cr_spin <label> <cmd> [args...]
_cr_spin() {
  local label="$1"; shift

  # Not a terminal (piped/redirected): no animation, just run it
  if [ ! -t 1 ]; then
    "$@"
    return $?
  fi

  local log
  log="$(mktemp)" || return 1

  local -a frames
  frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  local start=$EPOCHREALTIME spin_pid rc elapsed

  # Keep the function alive on Ctrl+C so cleanup below always runs
  setopt local_options local_traps
  trap ':' INT

  printf '\033[?25l'   # hide cursor

  # Spinner in the background (disowned: no job messages)
  (
    i=0
    while true; do
      printf '\r\033[K%s %s... %.1fs' "${frames[i % 10 + 1]}" "$label" $(( EPOCHREALTIME - start ))
      sleep 0.1
      (( i++ ))
    done
  ) &!
  spin_pid=$!

  # The real work, in the foreground (output captured to $log)
  "$@" > "$log" 2>&1
  rc=$?
  elapsed=$(( EPOCHREALTIME - start ))

  # Stop spinner, wait until it is really gone, restore cursor
  kill "$spin_pid" 2>/dev/null
  while kill -0 "$spin_pid" 2>/dev/null; do sleep 0.01; done
  printf '\033[?25h'

  # Summary line replaces the spinner line
  local color mark word
  if [ $rc -eq 0 ]; then
    color='\033[0;32m'; mark='✔'; word='done'
  elif [ $rc -eq 130 ]; then
    color='\033[0;33m'; mark='✘'; word='interrupted'
  else
    color='\033[0;31m'; mark='✘'; word='failed'
  fi
  printf '\r\033[K%b%s\033[0m %s... %s (%.1fs)\n' "$color" "$mark" "$label" "$word" "$elapsed"

  # Compiler output (warnings/errors) is printed after the summary
  if [ -s "$log" ]; then cat "$log"; fi
  rm -f "$log"

  return $rc
}

# Compile only, according to $_R_MODE
_cr_compile() {
  if [ "$_R_MODE" = "debug" ]; then
    _cr_spin "Compiling" \
    g++ -std=c++23 -g -O1 \
        -Wall -Wextra -Wshadow -Wconversion -Wfloat-equal \
        -DLOCAL -D_GLIBCXX_DEBUG -D_GLIBCXX_DEBUG_PEDANTIC \
        -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer \
        "$_R_SRC" -o "$_R_EXE"
  else
    g++ -std=c++23 -O2 \
        -Wall -Wextra -Wshadow \
        "$_R_SRC" -o "$_R_EXE"
  fi
}

# Debug-mode execution. The redirections live INSIDE this function
# so that _cr_spin can wrap the whole thing without being redirected itself.
_cr_exec_debug() {
  local timeout_limit="${_R_TIME}s"
  if command -v systemd-run >/dev/null 2>&1; then
    systemd-run --user --scope -q -p MemoryMax="${_R_MEM_MB}M" \
      timeout "$timeout_limit" ./"$_R_EXE" < input.txt > output.txt 2> debug.txt
  else
    timeout "$timeout_limit" ./"$_R_EXE" < input.txt > output.txt 2> debug.txt
  fi
}

_cr_run() {
  if [ ! -f "$_R_EXE" ]; then
    echo "Error: Executable '$_R_EXE' not found. Run crunio first."
    return 1
  fi

  if [ "$_R_SRC" -nt "$_R_EXE" ]; then
    echo "\033[0;33mWarning: '$_R_SRC' is newer than '$_R_EXE' (not recompiled?)\033[0m"
  fi

  _ensure_io_files

  local timeout_limit="${_R_TIME}s"
  local exit_status

  if [ "$_R_MODE" = "debug" ]; then
    _cr_spin "Running" _cr_exec_debug
    if command -v systemd-run >/dev/null 2>&1; then
      echo "Mode: DEBUG | Time Limit: $timeout_limit | Memory Limit: ${_R_MEM_MB} MB (cgroup)"
    else
      echo "Mode: DEBUG | Time Limit: $timeout_limit | Memory Limit: none (systemd-run not found)"
    fi
    exit_status=$?
  else
    echo "Mode: TEST | Time Limit: $timeout_limit | Memory Limit: ${_R_MEM_MB} MB"
    (
      ulimit -v $(( _R_MEM_MB * 1024 ))
      timeout "$timeout_limit" ./"$_R_EXE" < input.txt > output.txt 2> debug.txt
    )
    exit_status=$?
  fi

  if [ $exit_status -eq 124 ]; then
    echo "\033[0;31mTLE: Time Limit Exceeded! (Program ran for more than $timeout_limit)\033[0m"
    return 1
  elif [ $exit_status -eq 139 ] || [ $exit_status -eq 134 ] || [ $exit_status -eq 137 ]; then
    echo "\033[0;31mRE / MLE: Runtime Error or Memory Limit Exceeded!\033[0m"
    return 1
  elif [ $exit_status -ne 0 ]; then
    echo "\033[0;31mRE: Runtime Error (Exit code: $exit_status)\033[0m"
    return 1
  fi

  # Fix trailing newline
  if [ -s output.txt ] && [ "$(tail -c 1 output.txt)" != "" ]; then
    echo "" >> output.txt
  fi
  return 0
}

# # Run only: stale check, execution, exit code check, newline fix
# _cr_run() {
#   if [ ! -f "$_R_EXE" ]; then
#     echo "Error: Executable '$_R_EXE' not found. Run crunio first."
#     return 1
#   fi
#
#   if [ "$_R_SRC" -nt "$_R_EXE" ]; then
#     echo "\033[0;33mWarning: '$_R_SRC' is newer than '$_R_EXE' (not recompiled?)\033[0m"
#   fi
#
#   _ensure_io_files
#
#   local timeout_limit="${_R_TIME}s"
#
#   if [ "$_R_MODE" = "debug" ]; then
#     if command -v systemd-run >/dev/null 2>&1; then
#       echo "\033[0;33mTime and memory restrictions are not enforced in debug mode!\033[0m"
#       echo "Mode: DEBUG | Time Limit: $timeout_limit | Memory Limit: ${_R_MEM_MB} MB (cgroup)"
#       (
#         systemd-run --user --scope -q -p MemoryMax="${_R_MEM_MB}M" \
#           timeout "$timeout_limit" ./"$_R_EXE" < input.txt > output.txt 2> debug.txt
#       )
#     else
#       echo "Mode: DEBUG | Time Limit: $timeout_limit | Memory Limit: none (systemd-run not found)"
#       (
#         timeout "$timeout_limit" ./"$_R_EXE" < input.txt > output.txt 2> debug.txt
#       )
#     fi
#   else
#     echo "Mode: TEST | Time Limit: $timeout_limit | Memory Limit: ${_R_MEM_MB} MB"
#     (
#       ulimit -v $(( _R_MEM_MB * 1024 ))
#       timeout "$timeout_limit" ./"$_R_EXE" < input.txt > output.txt 2> debug.txt
#     )
#   fi
#
#   local exit_status=$?
#   if [ $exit_status -eq 124 ]; then
#     echo "\033[0;31mTLE: Time Limit Exceeded! (Program ran for more than $timeout_limit)\033[0m"
#     return 1
#   elif [ $exit_status -eq 139 ] || [ $exit_status -eq 134 ] || [ $exit_status -eq 137 ]; then
#     echo "\033[0;31mRE / MLE: Runtime Error or Memory Limit Exceeded!\033[0m"
#     return 1
#   elif [ $exit_status -ne 0 ]; then
#     echo "\033[0;31mRE: Runtime Error (Exit code: $exit_status)\033[0m"
#     return 1
#   fi
#
#   # Fix trailing newline
#   if [ -s output.txt ] && [ "$(tail -c 1 output.txt)" != "" ]; then
#     echo "" >> output.txt
#   fi
#   return 0
# }

# ---------- Commands ----------

# compile + run + io
crunio() {
  _cr_parse_args "$@" || return 1
  _cr_compile || return 1
  _cr_run
}

# run + io (no compile)
runio() {
  _cr_parse_args "$@" || return 1
  _cr_run
}

# compile + run + check
judge() {
  crunio "$@" && check
}

# run + check (no compile)
rjudge() {
  runio "$@" && check
}

# crunio() {
#   if [ -z "$1" ]; then
#     echo "Usage: crunio file.cpp -debug | crunio file.cpp [-test] [time] [mem]"
#     return 1
#   fi
#
#   local src="$1"
#   local exe="${src%.cpp}"
#   shift
#
#   # 1. Tangkap compile mode (default: test)
#   local mode="test"
#   if [[ "$1" == -* ]]; then
#     case "$1" in
#       -debug) mode="debug" ;;
#       -test)  mode="test" ;;
#       *)
#         echo "Error: Unknown option '$1' (available: -debug, -test)"
#         return 1
#         ;;
#     esac
#     shift
#   fi
#
#   _ensure_io_files
#
#   local timeout_limit mem_mb
#
#   if [ "$mode" = "debug" ]; then
#     # Parameter lain diabaikan, pakai batas tetap yang longgar
#     timeout_limit="${CRUNIO_DEBUG_TIME}s"
#     mem_mb="$CRUNIO_DEBUG_MEM_MB"
#     echo "Mode: DEBUG | Time Limit: $timeout_limit | Memory Limit: ${mem_mb} MB (cgroup)"
#
#     g++ -std=c++23 -g -O1 \
#         -Wall -Wextra -Wshadow -Wconversion -Wfloat-equal \
#         -DLOCAL -D_GLIBCXX_DEBUG -D_GLIBCXX_DEBUG_PEDANTIC \
#         -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer \
#         "$src" -o "$exe" || return 1
#
#     (
#       if command -v systemd-run >/dev/null 2>&1; then
#         systemd-run --user --scope -q -p MemoryMax="${mem_mb}M" \
#           timeout "$timeout_limit" ./"$exe" < input.txt > output.txt 2> debug.txt
#       else
#         timeout "$timeout_limit" ./"$exe" < input.txt > output.txt 2> debug.txt
#       fi
#     )
#   else
#     # Mode test: pakai [time limit] [mem limit]
#     timeout_limit="1s"
#     if [ -n "$1" ] && [[ "$1" =~ ^[0-9]+$ ]]; then
#       timeout_limit="${1}s"
#     fi
#
#     mem_mb=256
#     if [ -n "$2" ] && [[ "$2" =~ ^[0-9]+$ ]]; then
#       mem_mb="$2"
#     fi
#     echo "Mode: TEST | Time Limit: $timeout_limit | Memory Limit: ${mem_mb} MB"
#
#     g++ -std=c++23 -O2 \
#         -Wall -Wextra -Wshadow \
#         "$src" -o "$exe" || return 1
#
#     (
#       ulimit -v $(( mem_mb * 1024 ))
#       timeout "$timeout_limit" ./"$exe" < input.txt > output.txt 2> debug.txt
#     )
#   fi
#
#   local exit_status=$?
#   if [ $exit_status -eq 124 ]; then
#     echo "\033[0;31mTLE: Time Limit Exceeded! (Program ran for more than $timeout_limit)\033[0m"
#     return 1
#   elif [ $exit_status -eq 139 ] || [ $exit_status -eq 134 ] || [ $exit_status -eq 137 ]; then
#     echo "\033[0;31mRE / MLE: Runtime Error or Memory Limit Exceeded!\033[0m"
#     return 1
#   elif [ $exit_status -ne 0 ]; then
#     echo "\033[0;31mRE: Runtime Error (Exit code: $exit_status)\033[0m"
#     return 1
#   fi
#
#   # Fix trailing newline
#   if [ -s output.txt ] && [ "$(tail -c 1 output.txt)" != "" ]; then
#     echo "" >> output.txt
#   fi
# }

# runio() {
#   if [ -z "$1" ]; then
#     echo "Error: Please provide a source file (e.g., runio solusi.cpp)"
#     return 1
#   fi
#
#   local exe="${1%.cpp}"
#   if [ ! -f "$exe" ]; then
#     echo "Error: Executable '$exe' file was not found"
#     return 1
#   fi
#
#   _ensure_io_files
#
#   # 1. Tentukan Time Limit (Default: 1s)
#   local timeout_limit="1s"
#   if [ -n "$2" ] && [[ "$2" =~ ^[0-9]+$ ]]; then
#     timeout_limit="${2}s"
#   fi
#
#   # 2. Tentukan Memory Limit (Default: 256 MB)
#   local mem_limit_kb=262144
#   if [ -n "$3" ] && [[ "$3" =~ ^[0-9]+$ ]]; then
#     mem_limit_kb=$(( $3 * 1024 ))
#     echo "Time Limit: $timeout_limit | Memory Limit: $3 MB"
#   else
#     echo "Time Limit: $timeout_limit | Memory Limit: 256 MB"
#   fi
#
#   (
#     ulimit -v $mem_limit_kb
#     timeout "$timeout_limit" ./"$exe" < input.txt > output.txt 2> debug.txt
#   )
#
#   local exit_status=$?
#   if [ $exit_status -eq 124 ]; then
#     echo "\033[0;31mTLE: Time Limit Exceeded! (Program ran for more than $timeout_limit)\033[0m"
#     return 1
#   elif [ $exit_status -eq 139 ] || [ $exit_status -eq 134 ]; then
#     echo "\033[0;31mRE / MLE: Runtime Error or Memory Limit Exceeded!\033[0m"
#     return 1
#   elif [ $exit_status -ne 0 ]; then
#     echo "\033[0;31mRE: Runtime Error (Exit code: $exit_status)\033[0m"
#     return 1
#   fi
#
#   # Fix trailing newline (Ditambahkan agar konsisten dengan crunio)
#   if [ -s output.txt ] && [ "$(tail -c 1 output.txt)" != "" ]; then
#     echo "" >> output.txt
#   fi
# }

# Juri Lokal Otomatis (meneruskan semua parameter apa adanya ke crunio)
# judge() {
#   if [ -z "$1" ]; then
#     echo "Usage: judge file.cpp -debug | judge file.cpp [-test] [time] [mem]"
#     return 1
#   fi
#
#   crunio "$@" && check
# }

# Ketik 'clean' di terminal untuk menyapu bersih semua file biner hasil kompilasi
clean() {
  find . -type f -not -name "*.cpp" -not -name "*.hpp" -not -name "*.txt" -not -name ".*" -executable -delete
  echo "Project folder cleaned up!"
}

# Verify output against expected answer using diff with ANSI color alerts
check() {
  if [ ! -f expected.txt ]; then
    touch expected.txt
    echo "Error: 'expected.txt' not found. File created. Place the expected output inside it."
    return 1
  fi

  # Define ANSI color codes
  local green='\033[0;32m'
  local red='\033[0;31m'
  local reset='\033[0m'

  if diff -w output.txt expected.txt > /dev/null; then
    echo "${green}AC: Outputs match perfectly.${reset}"
  else
    echo "${red}WA: Misaligned outputs detected.${reset}"
    echo "=== DIFF ANALYSIS (Left: Actual | Right: Expected) ==="
    diff -y -w --color output.txt expected.txt
  fi
}

# Initialize session timer
start_cp() {
  CP_START_TIME=$(date +%s)
  echo "Timer initialized. Session started."
}

# Halt session timer and calculate elapsed duration
end_cp() {
  if [ -z "$CP_START_TIME" ]; then
    echo "Error: Active session not found. Execute 'start_cp' first."
    return 1
  fi
  local end_time=$(date +%s)
  local elapsed=$((end_time - CP_START_TIME))
  local min=$((elapsed / 60))
  local sec=$((elapsed % 60))
  echo "Session concluded. Elapsed time: $min minutes $sec seconds."
  unset CP_START_TIME
}

# Initialize an active, blocking session timer
timer_live() {
  CP_START_TIME=$(date +%s)
  echo "Timer started!"
  
  # Trap SIGINT (ctrl+c) to cleanly exit the loop and calculate final duration
  trap '
    echo ""
    end_time=$(date +%s)
    elapsed=$((end_time - CP_START_TIME))
    min=$((elapsed / 60))
    sec=$((elapsed % 60))
    echo "Session concluded. Elapsed time: $min minutes $sec seconds."
    trap - SIGINT
    return 0
  ' SIGINT

  # Continuous visual refresh loop using carriage return (\r)
  while true; do
    local current_time=$(date +%s)
    local elapsed=$((current_time - CP_START_TIME))
    local min=$((elapsed / 60))
    local sec=$((elapsed % 60))
    printf "\rElapsed Time: %02d:%02d" $min $sec
    sleep 1
  done
}

countdown() {
  local START_TIME=$(date +%s)
  # Ambil argumen pertama, jika kosong gunakan 120 menit (2 jam)
  local MINUTES=${1:-120}
  local TARGET_SECONDS=$((MINUTES * 60))
  
  echo "Timer active."

  trap '
    echo ""
    local END_TIME=$(date +%s)
    local ELAPSED=$((END_TIME - START_TIME))
    # Reset warna teks terminal ke bawaan (\e[0m)
    printf "\e[0mStopped: %02dm %02ds\n" $((ELAPSED / 60)) $((ELAPSED % 60))
    trap - SIGINT
    return 0
  ' SIGINT

  while true; do
    local CURRENT_TIME=$(date +%s)
    local ELAPSED=$((CURRENT_TIME - START_TIME))
    local MIN=$((ELAPSED / 60))
    local SEC=$((ELAPSED % 60))

    if [ $ELAPSED -ge $TARGET_SECONDS ]; then
      # Ganti warna Merah (31) dan Kuning (33) bergantian tiap detik
      local COLOR=31
      if [ $((SEC % 2)) -eq 0 ]; then
        COLOR=33
      fi
      
      # \e[1;${COLOR}m -> Angka 5 dibuang agar teks TIDAK kedap-kedip hilang muncul
      printf "\a\r\e[1;${COLOR}m[ TIME OVER: %02d:%02d ]\e[0m" $MIN $SEC
    else
      printf "\r[%02d:%02d]" $MIN $SEC
    fi

    sleep 1
  done
}


# ======================
# MULTI-TEST COMMANDS
# ======================

# multiparse: listen to Competitive Companion and save ALL test cases:
#   tests/1.in, tests/1.ans, tests/2.in, tests/2.ans, ...
# Old tests/*.in and tests/*.ans are removed first (only when a payload arrives).
multiparse() {
  echo "Listening on port 10043... Click the Competitive Companion button (Alt + P) in your browser."

  python3 - <<'PY'
import glob
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

def with_newline(s):
    return s if s == '' or s.endswith('\n') else s + '\n'

class CCListener(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers['Content-Length'])
        body = self.rfile.read(length)
        try:
            data = json.loads(body.decode('utf-8'))
            tests = data.get('tests', [])
            if not tests:
                print('\nError: No test cases found in payload.')
            else:
                os.makedirs('tests', exist_ok=True)
                for f in glob.glob('tests/*.in') + glob.glob('tests/*.ans'):
                    os.remove(f)
                for i, t in enumerate(tests, start=1):
                    with open(f'tests/{i}.in', 'w') as fi:
                        fi.write(t['input'])
                    with open(f'tests/{i}.ans', 'w') as fo:
                        fo.write(with_newline(t['output']))
                print(f'\nSaved {len(tests)} test case(s) to tests/ (1..{len(tests)}).')
        except Exception as e:
            print(f'\nError parsing JSON: {e}')
        self.send_response(200)
        self.end_headers()

    def log_message(self, format, *args):
        return

server = HTTPServer(('localhost', 10043), CCListener)
server.handle_request()
server.server_close()
PY
}

# ---------- Internal helpers for multijudge ----------

# Run the binary for ONE test (same limits as _cr_run, but with explicit files).
# Usage: _cr_exec <input> <output> <stderr>     (returns the program's exit code)
_cr_exec() {
  local infile="$1" outfile="$2" errfile="$3"
  local timeout_limit="${_R_TIME}s"

  if [ "$_R_MODE" = "debug" ]; then
    if command -v systemd-run >/dev/null 2>&1; then
      systemd-run --user --scope -q -p MemoryMax="${_R_MEM_MB}M" \
        timeout "$timeout_limit" ./"$_R_EXE" < "$infile" > "$outfile" 2> "$errfile"
    else
      timeout "$timeout_limit" ./"$_R_EXE" < "$infile" > "$outfile" 2> "$errfile"
    fi
  else
    (
      ulimit -v $(( _R_MEM_MB * 1024 ))
      timeout "$timeout_limit" ./"$_R_EXE" < "$infile" > "$outfile" 2> "$errfile"
    )
  fi
}

# Silent comparison, same rule as check (diff -w). Usage: _cr_same <actual> <expected>
_cr_same() {
  diff -w -q "$1" "$2" > /dev/null
}

# ---------- multijudge ----------

# multijudge <file.cpp> <-debug | -test> [time] [mem]
# Compile ONCE, run every tests/N.in, print one line per test + a summary.
# Does not touch input.txt / output.txt / debug.txt / expected.txt.
# Last-run output and stderr of each test are kept in .multi/N.out and .multi/N.err
multijudge() {
  _cr_parse_args "$@" || return 1

  # Numeric order: 1, 2, ..., 10 (not 1, 10, 2)
  setopt local_options numeric_glob_sort
  local -a infiles
  infiles=( tests/*.in(N) )

  if [ ${#infiles} -eq 0 ]; then
    echo "Error: No tests found in tests/. Run multiparse first."
    return 1
  fi

  _cr_compile || return 1

  mkdir -p .multi
  rm -f -- .multi/*(N)

  local green='\033[0;32m' red='\033[0;31m' yellow='\033[0;33m' reset='\033[0m'
  local total=${#infiles} passed=0
  local infile name ansfile outfile errfile verdict code started elapsed

  for infile in "${infiles[@]}"; do
    name="${${infile:t}%.in}"
    ansfile="tests/${name}.ans"
    outfile=".multi/${name}.out"
    errfile=".multi/${name}.err"

    if [ ! -f "$ansfile" ]; then
      printf '%b- Test %s  no answer file (tests/%s.ans)%b\n' "$yellow" "$name" "$name" "$reset"
      continue
    fi

    started=$EPOCHREALTIME
    _cr_exec "$infile" "$outfile" "$errfile"
    code=$?
    elapsed=$(( EPOCHREALTIME - started ))

    if [ $code -eq 124 ]; then
      verdict="TLE"
    elif [ $code -eq 137 ] || grep -q 'bad_alloc' "$errfile" 2>/dev/null; then
      verdict="MLE"
    elif [ $code -ne 0 ]; then
      verdict="RE"
    else
      # Fix trailing newline (same as _cr_run)
      if [ -s "$outfile" ] && [ "$(tail -c 1 "$outfile")" != "" ]; then
        echo "" >> "$outfile"
      fi
      if _cr_same "$outfile" "$ansfile"; then verdict="AC"; else verdict="WA"; fi
    fi

    if [ "$verdict" = "AC" ]; then
      printf '%b✔%b Test %s  AC  (%.2fs)\n' "$green" "$reset" "$name" "$elapsed"
      passed=$(( passed + 1 ))
    else
      printf '%b✘%b Test %s  %s\n' "$red" "$reset" "$name" "$verdict"
    fi
  done

  if [ "$passed" -eq "$total" ]; then
    # All passed: all green
    printf '%bSummary: %s/%s passed%b\n' "$green" "$passed" "$total" "$reset"
    return 0
  elif [ "$passed" -eq 0 ]; then
    # All failed: all red
    printf '%bSummary: %s/%s passed%b\n' "$red" "$passed" "$total" "$reset"
    return 1
  fi

  # Partial: default color (no color code)
  echo "Summary: $passed/$total passed"
  return 1
}


cpterm() {
    kitty --class cp-terminal --title cp-terminal --directory ~/competitive-programming/ &!
    kitten @ close-window --match id:$KITTY_WINDOW_ID
}

open_nvim_anim() {
  local template_file="${1:-contest_template.cpp}"
  local target_file="${2:-main.cpp}"
  local template_path="$(pwd)/$template_file"

  if [[ ! -f "$template_path" ]]; then
    echo "File template tidak ditemukan: $template_path"
    return 1
  fi

  nvim -c "set paste" \
       -c "set formatoptions-=r-=o" \
       -c "let lines = readfile('$template_path')" \
       -c "enew" \
       -c "for line in lines | for i in range(len(line)) | execute 'normal! a' . line[i] | redraw | sleep 1m | endfor | execute 'normal! o' | endfor" \
       -c "set nopaste" \
       -c "write! $target_file"
}

cp_workshop() {
    local mode="$1" # param 1
    local cp_dir=~/competitive-programming/
    local caller_id=$KITTY_WINDOW_ID

    if [[ ! -d "$cp_dir" ]]; then
        echo "Error: direktori '$cp_dir' tidak ditemukan." >&2
        return 1
    fi

    local tmpscript
    tmpscript=$(mktemp /tmp/cpstart-XXXXXX.sh)

    cat > "$tmpscript" <<EOF
#!/usr/bin/env zsh
cp_dir="$1"

# Tunggu sebentar sampai window lama benar-benar hilang dari layout tree
sleep 0.2

# 1. Main Editor
# hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-main --title cp-main --directory $cp_dir -e nvim main.cpp')"
# hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-main --title cp-main --directory $cp_dir -e zsh -c \"sleep 2 && nvim main.cpp; exec zsh\"')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-main --title cp-main --directory $cp_dir -e ~/.config/hypr/scripts/launch_cp.sh $mode')"
sleep 0.3

# 2. Debug
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
hyprctl dispatch "hl.dsp.layout('preselect d')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-debug --title cp-debug --directory $cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'watch -n 0.1 cat debug.txt\' | pv -qL 15; echo \'\'; sleep 0.5; watch -n 0.1 cat debug.txt\"')"
sleep 0.3

# 3. Input
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-debug)$' })"
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-input --title cp-input --directory $cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'nvim input.txt\' | pv -qL 15; echo \'\'; sleep 0.5; nvim input.txt\"')"
sleep 0.3

# 4. Output
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-debug)$' })"
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-output --title cp-output --directory $cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'watch -n 0.1 cat output.txt\' | pv -qL 15; echo \'\'; sleep 0.5; watch -n 0.1 cat output.txt\"')"
hyprctl dispatch "hl.dsp.window.resize({ x = 0, y = 350, relative = true })"
sleep 0.3

# 5. Expected
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-input)$' })"
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-expected --title cp-expected --directory $cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'watch -n 0.1 cat expected.txt\' | pv -qL 15; echo \'\'; sleep 0.5; watch -n 0.1 cat expected.txt\"')"
sleep 0.3

# 6. Timer
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-timer --title cp-timer --directory $cp_dir -e zsh -ic \"sleep 2; sl; clear; echo \'flow state countdown\' | pv -qL 30; sleep 1; countdown 60; exec zsh\"')"
sleep 0.3

# 7. Browser Soal
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-timer)$' })"
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('google-chrome-stable --profile-directory="Default" --class=cp-chrome')"
sleep 0.7

# 8. Terminal Interaktif
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-timer)$' })"
hyprctl dispatch "hl.dsp.layout('preselect d')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-terminal --title cp-terminal --directory $cp_dir')"
sleep 0.3

hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
hyprctl dispatch "hl.dsp.window.resize({ x = -150, y = 0, relative = true })"

hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-timer)$' })"
hyprctl dispatch "hl.dsp.window.resize({ x = -330, y = -270, relative = true })"

# Seru seruan aja
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-timer)$' })"
hyprctl dispatch "hl.dsp.exec_cmd('zsh -c \"(timeout 2s sl 2>/dev/null || sleep 2); clear; echo \\\"flow state countdown\\\"; countdown 60; exec zsh\"')"

hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"

rm -f "$0"
EOF

    chmod +x "$tmpscript"

    # Jalankan background runner DULAN
    setsid zsh "$tmpscript" "$cp_dir" </dev/null &>/dev/null &
    disown

    # MATIKAN terminal pemanggil SEKARANG JUGA di proses utama
    if [[ -n "$caller_id" ]]; then
        kitten @ close-window --match id:"$caller_id"
    fi
}


cp_double_workshop() {
    local mode="$1" # param 1
    local cp_dir=~/competitive-programming/
    local caller_id=$KITTY_WINDOW_ID

    if [[ ! -d "$cp_dir" ]]; then
        echo "Error: direktori '$cp_dir' tidak ditemukan." >&2
        return 1
    fi

    local tmpscript
    tmpscript=$(mktemp /tmp/cpdouble-XXXXXX.sh)

    cat > "$tmpscript" <<EOF
#!/usr/bin/env zsh
cp_dir="\$1"
mode="$mode"

# Tunggu sebentar sampai window lama benar-benar hilang dari layout tree
sleep 0.2

# ==========================================
# WORKSPACE 2: Area Utama CP (Editor, Terminal, Timer, Browser)
# ==========================================
hyprctl dispatch workspace 2
sleep 0.1

# 1. Main Editor
hyprctl dispatch "hl.dsp.exec_cmd('[workspace 2] kitty --class cp-main --title cp-main --directory \$cp_dir -e ~/.config/hypr/scripts/launch_cp.sh \$mode')"
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
sleep 0.3

# 2. Browser Soal (di sebelah timer)
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('[workspace 2] google-chrome-stable --profile-directory=\"Default\" --class=cp-chrome')"
sleep 0.7

# 3. Terminal Interaktif (di samping editor)
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
hyprctl dispatch "hl.dsp.layout('preselect d')"
hyprctl dispatch "hl.dsp.exec_cmd('[workspace 2] kitty --class cp-terminal --title cp-terminal --directory \$cp_dir')"
sleep 0.3

hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
hyprctl dispatch "hl.dsp.window.resize({ x = 0, y = 250, relative = true })"
sleep 0.3


# ==========================================
# WORKSPACE 3: Panel I/O & Debug (4 Jendela)
# ==========================================
hyprctl dispatch workspace 3
sleep 0.2

# 5. Input
hyprctl dispatch "hl.dsp.exec_cmd('[workspace 3] kitty --class cp-input --title cp-input --directory \$cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'nvim input.txt\' | pv -qL 15; echo \'\'; sleep 0.5; nvim input.txt\"')"
sleep 0.3

# 6. Debug
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-input)$' })"
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('[workspace 3] kitty --class cp-debug --title cp-debug --directory \$cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'watch -n 0.1 cat debug.txt\' | pv -qL 15; echo \'\'; sleep 0.5; watch -n 0.1 cat debug.txt\"')"
sleep 0.3

# 7. Output
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-input)$' })"
hyprctl dispatch "hl.dsp.layout('preselect d')"
hyprctl dispatch "hl.dsp.exec_cmd('[workspace 3] kitty --class cp-output --title cp-output --directory \$cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'watch -n 0.1 cat output.txt\' | pv -qL 15; echo \'\'; sleep 0.5; watch -n 0.1 cat output.txt\"')"
sleep 0.3

# 8. Expected
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-debug)$' })"
hyprctl dispatch "hl.dsp.layout('preselect d')"
hyprctl dispatch "hl.dsp.exec_cmd('[workspace 3] kitty --class cp-expected --title cp-expected --directory \$cp_dir -e zsh -ic \"clear; sleep 1; echo -n \'watch -n 0.1 cat expected.txt\' | pv -qL 15; echo \'\'; sleep 0.5; watch -n 0.1 cat expected.txt\"')"
sleep 0.3

# ==========================================
# SAPU BERSIH (Pastikan posisinya di 2 dan 3)
# ==========================================
hyprctl dispatch movetoworkspacesilent "2,class:^(cp-main)$"
hyprctl dispatch movetoworkspacesilent "2,class:^(cp-terminal)$"
hyprctl dispatch movetoworkspacesilent "2,class:^(cp-timer)$"
hyprctl dispatch movetoworkspacesilent "2,class:^(cp-chrome)$"

hyprctl dispatch movetoworkspacesilent "3,class:^(cp-debug)$"
hyprctl dispatch movetoworkspacesilent "3,class:^(cp-input)$"
hyprctl dispatch movetoworkspacesilent "3,class:^(cp-output)$"
hyprctl dispatch movetoworkspacesilent "3,class:^(cp-expected)$"

# Kembali fokus utama ke Workspace 2 (Editor)
hyprctl dispatch workspace 2
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"

rm -f "\$0"
EOF

    chmod +x "$tmpscript"

    # Jalankan background runner
    setsid zsh "$tmpscript" "$cp_dir" </dev/null &>/dev/null &
    disown

    # Matikan terminal pemanggil asal
    if [[ -n "$caller_id" ]]; then
        kitten @ close-window --match id:"$caller_id"
    fi
}



zen() {
    # Fokus ke window cp-main, lalu lebarkan secara horisontal & vertikal
    hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
    hyprctl dispatch "hl.dsp.window.resize({ x = 300, y = 200, relative = true })"
}

unzen() {
    # Kembalikan ukuran cp-main ke proporsi semula
    hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
    hyprctl dispatch "hl.dsp.window.resize({ x = -300, y = -200, relative = true })"
}

cpclose() {
    # 1. Simpan dan tutup Neovim secara aman jika ada
    pkill -f "nvim.*main.cpp" 2>/dev/null
    pkill -f "nvim.*input.txt" 2>/dev/null

    # 2. Kill terminal kitty spesifik CP berdasarkan class/title
    pkill -f "kitty --class cp-" 2>/dev/null

    # 3. Kill Chrome khusus instance CP
    pkill -f "chrome.*cp-chrome" 2>/dev/null

    # 4. Hapus sisa file swap Neovim jika ada
    local cp_dir=~/competitive-programming/
    rm -f "$cp_dir"/.*.swp "$cp_dir"/.*.swo 2>/dev/null
}

cptest() {
    local cp_dir=~/competitive-programming/
    local caller_id=$KITTY_WINDOW_ID

    if [[ ! -d "$cp_dir" ]]; then
        echo "❌ Error: direktori '$cp_dir' tidak ditemukan." >&2
        return 1
    fi

    local tmpscript
    tmpscript=$(mktemp /tmp/cptest-XXXXXX.sh)

    cat > "$tmpscript" <<'EOF'
#!/usr/bin/env zsh
cp_dir="$1"

sleep 0.2

# 1. Buka Main Editor
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-main --title cp-main --directory $cp_dir -e nvim main.cpp')"
sleep 0.4

# 2. Buka Debug
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-main)$' })"
hyprctl dispatch "hl.dsp.layout('preselect r')"
hyprctl dispatch "hl.dsp.exec_cmd('kitty --class cp-debug --title cp-debug --directory $cp_dir -e watch -n 0.1 cat debug.txt')"
sleep 0.4

# 3. Focus ke cp-debug, ubah split ke bawah
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-debug)$' })"
hyprctl dispatch "hl.dsp.layout('togglesplit')"
sleep 0.2

# 4. RESIZE PANEL BAWAH
# Opsi A: Via Lua Eval
hyprctl dispatch "hl.dsp.focus({ window = 'class:^(cp-debug)$' })"
hyprctl dispatch "hl.dsp.window.resize({ x = 0, y = 350, relative = true })"

rm -f "$0"
EOF

    chmod +x "$tmpscript"

    setsid zsh "$tmpscript" "$cp_dir" </dev/null &>/dev/null &
    disown

    if [[ -n "$caller_id" ]]; then
        kitten @ close-window --match id:"$caller_id"
    fi
}


# ======================
# ADVANCED CUSTOM SYNTAX
# ======================
# Listen to Competitive Companion and parse a specific test case based on an optional parameter
parse() {
  # Default to index 0 (Sample Case 1) if no argument is provided
  local target_index=0
  
  if [ -n "$1" ]; then
    # Safeguard: Check if the argument is a valid positive integer
    if [[ "$1" =~ ^[0-9]+$ ]]; then
      # Convert 1-based user input (1, 2, 3) to 0-based index (0, 1, 2)
      if [ "$1" -gt 0 ]; then
        target_index=$(( $1 - 1 ))
      fi
    else
      echo "Warning: Invalid parameter '$1' (not a number). Falling back to Sample Case 1."
    fi
  fi

  echo "Listening on port 10043... Click the Competitive Companion button (Alt + P) in your browser."
  
  python3 -c "
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

class CCListener(BaseHTTPRequestHandler):
    def do_POST(self):
        content_length = int(self.headers['Content-Length'])
        post_data = self.rfile.read(content_length)
        
        try:
            data = json.loads(post_data.decode('utf-8'))
            
            if 'tests' in data and len(data['tests']) > 0:
                total_cases = len(data['tests'])
                idx = $target_index
                
                # Safeguard: If the requested index is out of bounds, fallback to 0
                if idx >= total_cases or idx < 0:
                    print(f'\nWarning: Requested Case {idx + 1} exceeds total available cases ({total_cases}). Falling back to Sample Case 1.')
                    idx = 0
                
                # Write the selected test case
                with open('input.txt', 'w') as f_in:
                    f_in.write(data['tests'][idx]['input'])
                with open('expected.txt', 'w') as f_out:
                    f_out.write(data['tests'][idx]['output'])
                
                # Fixed string formatting to prevent Zsh/Python quote collision
                print(f'\nParsing concluded. input.txt and expected.txt are updated with Sample Case {idx + 1}/{total_cases}.')
            else:
                print('\nError: No test cases found in payload.')
        except Exception as e:
            print(f'\nError parsing JSON: {e}')
            
        self.send_response(200)
        self.end_headers()
        sys.exit(0)

    def log_message(self, format, *args):
        return

server = HTTPServer(('localhost', 10043), CCListener)
server.handle_request()
"
}

# Profile/Benchmark: Ukur konsumsi waktu nyata dan peak memory dari program
profile() {
  if [ -z "$1" ]; then
    echo "Error: Please provide a source file (e.g., profile solusi.cpp)"
    return 1
  fi

  local exe="${1%.cpp}"
  _ensure_io_files

  # 1. Parsing parameter opsional dengan default value + validasi regex angka (Fixed Bug)
  local timeout_limit="3s"
  if [ -n "$2" ] && [[ "$2" =~ ^[0-9]+$ ]]; then
    timeout_limit="${2}s"
  fi

  local mem_limit_kb=262144 # 256 MB
  if [ -n "$3" ] && [[ "$3" =~ ^[0-9]+$ ]]; then
    mem_limit_kb=$(( $3 * 1024 ))
  fi

  # 2. Kompilasi kode C++
  echo "Compiling $1..."
  g++ -std=c++23 -O2 -Wall -Wextra -Wshadow -DLOCAL -D_GLIBCXX_DEBUG "$1" -o "$exe" || return 1

  echo "Profiling execution with Max Time: $timeout_limit | Max Memory: $((mem_limit_kb / 1024)) MB..."
  echo "----------------------------------------"

  # Berkas temporer untuk menangkap log dari GNU time
  local time_log=$(mktemp)

  # 3. Eksekusi di dalam sub-shell dengan ulimit dan GNU time
  (
    ulimit -v $mem_limit_kb
    /usr/bin/time -f "%e %M" -o "$time_log" timeout "$timeout_limit" ./"$exe" < input.txt > output.txt 2> debug.txt
  )
  
  local exit_status=$?

  # 4. Evaluasi Status Utama
  if [ $exit_status -eq 124 ]; then
    echo "\033[0;31mRESULT: TLE (Time Limit Exceeded)\033[0m"
  elif [ $exit_status -eq 139 ] || [ $exit_status -eq 134 ]; then
    echo "\033[0;31mRESULT: RE / MLE (Runtime Error or Memory Limit Exceeded)\033[0m"
  elif [ $exit_status -ne 0 ]; then
    echo "\033[0;31mRESULT: RE (Runtime Error with Exit Code: $exit_status)\033[0m"
  else
    echo "\033[0;32mRESULT: Success / Finished\033[0m"
  fi

  # 5. Parsing Log dengan Proteksi Teks Error
  if [ -f "$time_log" ]; then
    read -r runtime_sec peak_mem_kb < "$time_log"
    rm -f "$time_log"

    echo "----------------------------------------"
    echo "\033[1;36m[METRICS ANALYSIS]\033[0m"

    # Jalankan validasi: Apakah peak_mem_kb berisi digit angka murni?
    if [[ "$peak_mem_kb" =~ ^[0-9]+$ ]]; then
      # Jika berupa angka murni, kalkulasi aman dilakukan
      local peak_mem_mb=$(echo "scale=2; $peak_mem_kb / 1024" | bc 2>/dev/null || printf "%.2f" $((peak_mem_kb / 1024)))
      echo "Execution Time : ${runtime_sec} seconds"
      echo "Peak Memory Usage: ${peak_mem_mb} MB (${peak_mem_kb} KB)"
    else
      # Jika log berisi teks "Command terminated by...", tampilkan fallback aman
      echo "Execution Time : N/A (Process cut short)"
      echo "Peak Memory Usage: N/A (Allocation failed or terminated violently)"
      echo "\033[0;33mHint: Check 'debug.txt' to trace the exact crash reason.\033[0m"
    fi
    echo "----------------------------------------"
  fi
}

# CP CLI Toolkit Manual Documentation
cphelp() {
  local c_cmd='\033[1;36m'   # Cyan
  local c_arg='\033[0;33m'   # Yellow
  local c_desc='\033[0;37m'  # White
  local c_head='\033[1;32m'  # Green
  local c_rst='\033[0m'      # Reset

  echo -e "${c_head}=== COMPETITIVE PROGRAMMING CLI TOOLKIT ===${c_rst}"
  echo -e "Syntax: ${c_cmd}command${c_arg} <required> [optional (default)]${c_rst}\n"

  echo -e "${c_head}[ Session & Timer ]${c_rst}"
  printf "  ${c_cmd}%-35s${c_desc}%s${c_rst}\n" "start_cp" "Start background session timer"
  printf "  ${c_cmd}%-35s${c_desc}%s${c_rst}\n" "end_cp" "Stop timer & print total elapsed duration"
  printf "  ${c_cmd}%-35s${c_desc}%s${c_rst}\n" "timer_live" "Launch real-time blocking terminal clock (Ctrl+C to stop)"
  printf "  ${c_cmd}%-35s${c_desc}%s${c_rst}\n" "countdown [min]" "Start live timer (default 120m, e.g., 'countdown 15')"
  echo ""

  echo -e "${c_head}[ File Management ]${c_rst}"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "parse" "[case_idx(1)]" "Fetch sample case from Competitive Companion extension"
  printf "  ${c_cmd}%-35s${c_desc}%s${c_rst}\n" "clean" "Remove all compiled binary executables"
  echo ""

  echo -e "${c_head}[ Interactive Execution ]${c_rst}"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "crun" "<file.cpp>" "Compile C++23 & execute with manual terminal input"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "run" "<file.cpp>" "Execute existing binary with manual terminal input"
  echo ""

  echo -e "${c_head}[ Automated Sandbox ]${c_rst}"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "crunio" "<file> [time] [mem]" "Compile & run via input.txt with TLE/MLE protection"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "runio" "<file> [time] [mem]" "Run existing binary via input.txt with TLE/MLE protection"
  echo ""

  echo -e "${c_head}[ Evaluation & Benchmarking ]${c_rst}"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "judge" "<file> [time] [mem]" "Pipeline: crunio -> automated verification (AC/WA)"
  printf "  ${c_cmd}%-35s${c_desc}%s${c_rst}\n" "check" "Evaluate output.txt vs expected.txt via side-by-side diff"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "profile" "<file> [time] [mem]" "Measure precise execution duration and peak RAM usage"
  printf "  ${c_cmd}%-15s${c_arg}%-20s${c_desc}%s${c_rst}\n" "stress" "[iter(100)] [time(1s)] [mem(256)]" " Automated stress test loop with peak analysis"
  echo "------------------------------------------------"
}

# Automated Stress Testing Pipeline with 6-Line Minimalist Debug Reporting
stress() {
  # 1. Validasi Keberadaan File Sumber
  if [ ! -f main.cpp ] || [ ! -f brute.cpp ] || [ ! -f gen.cpp ]; then
    echo "\033[0;31mError: Stress testing requires main.cpp, brute.cpp, and gen.cpp to exist.\033[0m"
    return 1
  fi

  # 2. Parsing Parameter Opsional (Default: 100 iters, 1s, 256MB)
  local max_iter=100
  if [ -n "$1" ] && [[ "$1" =~ ^[0-9]+$ ]]; then
    max_iter=$1
  fi

  local timeout_limit="1s"
  if [ -n "$2" ] && [[ "$2" =~ ^[0-9]+$ ]]; then
    timeout_limit="${2}s"
  fi

  local mem_limit_kb=262144 # 256 MB
  if [ -n "$3" ] && [[ "$3" =~ ^[0-9]+$ ]]; then
    mem_limit_kb=$(( $3 * 1024 ))
  fi

  _ensure_io_files

  # 3. Kompilasi Seluruh Berkas
  echo "Compiling sources..."
  g++ -std=c++23 -O2 -Wall -Wextra -Wshadow main.cpp -o main_stress || return 1
  g++ -std=c++23 -O2 brute.cpp -o brute_stress || { rm -f main_stress; return 1; }
  g++ -std=c++23 -O2 gen.cpp -o gen_stress || { rm -f main_stress brute_stress; return 1; }

  echo "Stress testing: $max_iter iterations | Max: $timeout_limit | Max: $((mem_limit_kb / 1024)) MB"
  echo "------------------------------------------------"

  local i=1
  local bug_found=0

  # Variabel untuk mencatat rekor tertinggi (Peak Metrics)
  local max_time_used=0.00
  local max_mem_used_kb=0
  local time_log=$(mktemp)
  local internal_debug_log=$(mktemp)

  # 4. Loop Pengujian
  while [ $i -le $max_iter ]; do
    # Generate input langsung ke input.txt
    ./gen_stress > input.txt

    # Eksekusi di dalam sub-shell agar ulimit tidak bocor ke shell utama
    (
      ulimit -v $mem_limit_kb
      /usr/bin/time -f "%e %M" -o "$time_log" timeout "$timeout_limit" ./main_stress < input.txt > output.txt 2> "$internal_debug_log"
    )
    local status_main=$?

    # Baca KEDUA nilai dari GNU time (waktu + memori) — konsisten dengan profile()
    local current_time="0.00"
    local current_mem_kb=0
    if [ -f "$time_log" ]; then
      read -r current_time current_mem_kb < "$time_log"
    fi

    # Hitung ukuran metrik input untuk laporan (baris & token)
    local in_lines=$(wc -l < input.txt | tr -d ' ')
    local in_tokens=$(wc -w < input.txt | tr -d ' ')

    # Evaluasi jika terjadi TLE
    if [ $status_main -eq 124 ]; then
      echo -e "\n\033[0;31m[Testcase #$i] TLE: Program ran for more than $timeout_limit!\033[0m"
      echo "! TLE at #$i [> $timeout_limit]" > debug.txt
      echo "! Actual  : TIMEOUT" >> debug.txt
      echo "! Expected: N/A" >> debug.txt
      echo "! Input   : $in_lines lines, $in_tokens tokens" >> debug.txt
      echo "! Context : Execution limit breached" >> debug.txt
      echo "! -- Code Debug Log --" >> debug.txt
      [ -f "$internal_debug_log" ] && cat "$internal_debug_log" >> debug.txt
      bug_found=1
      break

    # Evaluasi jika terjadi RE / MLE
    elif [ $status_main -eq 139 ] || [ $status_main -eq 134 ] || [ $status_main -ne 0 ]; then
      echo -e "\n\033[0;31m[Testcase #$i] RE / MLE: Program crashed or breached memory limit!\033[0m"
      echo "! RE/MLE at #$i (Code: $status_main)" > debug.txt
      echo "! Actual  : CRASHED" >> debug.txt
      echo "! Expected: N/A" >> debug.txt
      echo "! Input   : $in_lines lines, $in_tokens tokens" >> debug.txt
      echo "! Context : Runtime error or memory limit" >> debug.txt
      echo "! -- Code Debug Log --" >> debug.txt
      [ -f "$internal_debug_log" ] && cat "$internal_debug_log" >> debug.txt
      bug_found=1
      break
    fi

# Update Peak Metrics jika iterasi ini sukses dan murni angka
if [[ "$current_mem_kb" =~ ^[0-9]+$ ]]; then
  if [ "$current_mem_kb" -gt "$max_mem_used_kb" ]; then
    max_mem_used_kb=$current_mem_kb
  fi
  if [[ $(echo "$current_time > $max_time_used" | bc) -eq 1 ]]; then
    max_time_used=$current_time
  fi
fi

    # Eksekusi brute -> expected.txt
    ./brute_stress < input.txt > expected.txt

    # Komparasi output.txt vs expected.txt (WA)
    if ! diff -w output.txt expected.txt > /dev/null; then
      echo -e "\n\033[0;31m[Testcase #$i] WA: Counter-case found!\033[0m"

      local actual_val=$(head -n 1 output.txt | cut -c1-30)
      local expected_val=$(head -n 1 expected.txt | cut -c1-30)

      echo "! WA at #$i [${current_time}s]" > debug.txt
      echo "! Actual  : $actual_val" >> debug.txt
      echo "! Expected: $expected_val" >> debug.txt
      echo "! Input   : $in_lines lines, $in_tokens tokens" >> debug.txt
      echo "! Context : Output token mismatch" >> debug.txt
      echo "! -- Code Debug Log --" >> debug.txt
      [ -f "$internal_debug_log" ] && cat "$internal_debug_log" >> debug.txt

      bug_found=1
      break
    fi

    # Tampilkan progres secara live
    printf "\r\033[0;32mPassed testcase #%d/%d\033[0m" $i $max_iter
    i=$((i + 1))
  done

  # Hapus file log temporer GNU time dan internal debug
  rm -f "$time_log" "$internal_debug_log"
  echo ""
  echo "------------------------------------------------"

  # 5. Pasca Eksekusi & Pembersihan Biner
  rm -f main_stress brute_stress gen_stress

  if [ $bug_found -eq 1 ]; then
    echo -e "\033[1;33m[STRESS STOPPED]\033[0m"
    echo "Check your 4 windows now. The exact failing case is frozen inside them."
  else
    local max_mem_used_mb=$(echo "scale=2; $max_mem_used_kb / 1024" | bc 2>/dev/null || printf "%.2f" $((max_mem_used_kb / 1024)))
    echo -e "\033[1;32m[STRESS SUCCESS]\033[0m All $max_iter testcases matched perfectly."
    echo -e "\033[1;36m[PEAK PERFORMANCE ANALYSIS]\033[0m"
    echo "Worst Execution Time : ${max_time_used} seconds"
    echo "Peak Memory Usage    : ${max_mem_used_mb} MB (${max_mem_used_kb} KB)"
    echo "------------------------------------------------"
    echo "" > debug.txt
  fi
}
