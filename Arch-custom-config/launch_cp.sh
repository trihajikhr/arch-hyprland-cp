# lokasi peletakan file: ~/.config/hypr/scripts/launch_cp.sh

#!/bin/zsh

# ====================================================
# CONFIGURATION
# ====================================================
CLIST_USER="Riveris"
CLIST_KEY="b04f79da239b65f2a338175b8ae966a7d2958d00"
CF_HANDLE="Riveris"

# ====================================================
# HELPER FUNCTIONS
# ====================================================
spin() {
    # Gunakan parameter pertama ($1), jika tidak ada/kosong, default ke 4
    local count=${1:-4}

    printf "\e[s" 
    for i in $(seq 1 "$count"); do
        for s in '/' '-' '\\' '|'; do
            printf "\e[u[%s]" "$s"
            sleep 0.03
        done
    done
    printf "\e[u    \e[u"
}

check_internet_connection() {
    ping -c 1 8.8.8.8 >/dev/null 2>&1
}

# ====================================================
# MODULAR MODULES
# ====================================================

# Module 1: System Initialization
init_system() {
    clear
    sleep 0.2
    
    echo -n "Welcome back, " | pv -qL 70
    spin
    echo "Administrator!"

    echo -n "Preparing all system... " | pv -qL 70
    spin 25

    if check_internet_connection; then
        ONLINE=true
        echo "ONLINE"
        echo "Fetching telemetry data & upcoming contest schedules..."
    else
        ONLINE=false
        echo "OFFLINE"
        echo "Network connection unavailable. Bypassing online telemetries..."
    fi
    echo ""
}

# Module 2: Codeforces Telemetry
fetch_codeforces_telemetry() {
    echo -n "Fetching Codeforces telemetry ($CF_HANDLE)... " | pv -qL 70
    spin

    RATING_HIST=$(curl -s --max-time 4 "https://codeforces.com/api/user.rating?handle=${CF_HANDLE}")
    STATUS_R=$(echo "$RATING_HIST" | jq -r '.status' 2>/dev/null)

    if [ "$STATUS_R" = "OK" ]; then
        echo "OK"
        LAST_CONTEST=$(echo "$RATING_HIST" | jq -r '.result[-1]')
        if [ "$LAST_CONTEST" != "null" ] && [ -n "$LAST_CONTEST" ]; then
            C_NAME=$(echo "$LAST_CONTEST" | jq -r '.contestName')
            OLD_R=$(echo "$LAST_CONTEST" | jq -r '.oldRating')
            NEW_R=$(echo "$LAST_CONTEST" | jq -r '.newRating')
            DIFF=$((NEW_R - OLD_R))

            if [ $DIFF -ge 0 ]; then
                echo "  ├─ Last Contest  : $C_NAME"
                echo "  ├─ Rating Delta  : +$DIFF ($OLD_R -> $NEW_R)"
            else
                echo "  ├─ Last Contest  : $C_NAME"
                echo "  ├─ Rating Delta  : $DIFF ($OLD_R -> $NEW_R)"
            fi
        fi
    else
        echo "FAILED"
    fi

    SUBMISSIONS=$(curl -s --max-time 4 "https://codeforces.com/api/user.status?handle=${CF_HANDLE}&from=1&count=50")
    STATUS_S=$(echo "$SUBMISSIONS" | jq -r '.status' 2>/dev/null)

    if [ "$STATUS_S" = "OK" ]; then
        LAST_SUB_TIME=$(echo "$SUBMISSIONS" | jq -r '.result[0].creationTimeSeconds')
        LAST_VERDICT=$(echo "$SUBMISSIONS" | jq -r '.result[0].verdict')
        NOW=$(date +%s)
        TIME_DIFF=$((NOW - LAST_SUB_TIME))

        HOURS=$((TIME_DIFF / 3600))
        MINS=$(((TIME_DIFF % 3600) / 60))
        
        [ $HOURS -ge 24 ] && TIME_STR="$((HOURS / 24))d ago" || TIME_STR="${HOURS}h ${MINS}m ago"

        UNSOLVED_IDX=$(echo "$SUBMISSIONS" | jq -r '[.result[] | select(.verdict!="OK" and .verdict!="TESTING")] | .[0]')
        if [ -n "$UNSOLVED_IDX" ] && [ "$UNSOLVED_IDX" != "null" ]; then
            P_CONTEST=$(echo "$UNSOLVED_IDX" | jq -r '.problem.contestId')
            P_INDEX=$(echo "$UNSOLVED_IDX" | jq -r '.problem.index')
            P_NAME=$(echo "$UNSOLVED_IDX" | jq -r '.problem.name')
            echo "  ├─ Upsolve Target: $P_CONTEST$P_INDEX - $P_NAME"
        else
            echo "  ├─ Upsolve Target: Clear"
        fi
        echo "  └─ Last Sub      : $TIME_STR ($LAST_VERDICT)"
    fi
    echo ""
}

# Module 3: Clist Contest Schedule
fetch_clist_contests() {
    echo -n "Scanning CP schedule (Next 7 days)... " | pv -qL 70
    spin

    NOW_ISO=$(date -u +"%Y-%m-%dT%H:%M:%S")
    NEXT_WEEK_ISO=$(date -u -d "+7 days" +"%Y-%m-%dT%H:%M:%S")
    ALLOWED_RESOURCES="codeforces.com,leetcode.com,atcoder.jp,luogu.com.cn,codechef.com,hackerrank.com,naukri.com,tlx.toki.id,topcoder.com,nowcoder.com,hackerearth.com,csacademy.com"

    RESPONSE=$(curl -s --max-time 5 \
        "https://clist.by/api/v2/contest/?username=${CLIST_USER}&api_key=${CLIST_KEY}&start__gt=${NOW_ISO}&start__lt=${NEXT_WEEK_ISO}&resource__in=${ALLOWED_RESOURCES}&kind__ne=ctf&order_by=start&limit=15")

    if [ -z "$RESPONSE" ] || echo "$RESPONSE" | grep -q '"detail"'; then
        echo "FAILED"
    else
        echo "OK"
        NOW_SEC=$(date +%s)

        echo "$RESPONSE" | jq -c '.objects[]' 2>/dev/null | while read -r contest; do
            PLATFORM=$(echo "$contest" | jq -r '.resource' | sed 's/\.com\|\.org\|\.by\|\.jp\|\.cn\|\.id//g')
            NAME=$(echo "$contest" | jq -r '.event')
            START_STR=$(echo "$contest" | jq -r '.start')
            
            CLEAN_DATE=$(echo "$START_STR" | sed 's/T/ /g')
            START_SEC=$(date -u -d "$CLEAN_DATE" +%s 2>/dev/null)

            if [ -n "$START_SEC" ]; then
                DIFF=$((START_SEC - NOW_SEC))
                if [ $DIFF -gt 0 ]; then
                    HOURS=$((DIFF / 3600))
                    DAYS=$((HOURS / 24))
                    REM_HOURS=$((HOURS % 24))
                    MINS=$(((DIFF % 3600) / 60))

                    [ $DAYS -gt 0 ] && TIME_LEFT="${DAYS}d ${REM_HOURS}h" || TIME_LEFT="${HOURS}h ${MINS}m"

                    echo "  ├─ [$PLATFORM] $NAME"
                    echo "  │  └─ Starts in : $TIME_LEFT"
                fi
            fi
        done
    fi
    echo ""
}

# Helper Nvim
open_nvim_anim() {
  local template_file="${1:-contest_template.cpp}"
  local target_file="${2:-main.cpp}"
  local template_path="$(pwd)/template/$template_file"

  if [[ ! -f "$template_path" ]]; then
    echo "File template tidak ditemukan: $template_path"
    return 1
  fi

  nvim -c "let lines = readfile('$template_path')" \
       -c "enew" \
       -c "lua local lines = vim.g.lines; for i, line in ipairs(lines) do vim.api.nvim_buf_set_lines(0, i-1, i, false, {''}); for j = 1, #line do vim.api.nvim_buf_set_text(0, i-1, j-1, i-1, j-1, {line:sub(j,j)}); vim.api.nvim_win_set_cursor(0, {i, j}); vim.cmd('redraw'); vim.cmd('sleep 1m') end end" \
       -c "write! $target_file" \
       -c "edit!" \
       -c "filetype detect"
}

# Module 4: Environment Launcher
launch_environment() {
    local mode="$1" # <--- 1. Tangkap parameter mode

    echo ""
    echo -n "Preparing to enter nvim in "
    
    # Countdown 10 detik dengan update di baris yang sama
    for i in {10..1}; do
        printf "%2d seconds..." "$i"
        sleep 1
        printf "\b\b\b\b\b\b\b\b\b\b\b\b\b"
    done
    printf "0 seconds... \n\n"

    echo -n "Good luck Administrator..." | pv -qL 50
    echo ""
    sleep 0.2
    
    # Animasi mengetik 'nvim main.cpp'
    echo -n "nvim main.cpp   " | pv -qL 50
    spin 5
    echo ""

    # <--- 2. Logika percabangan mode
    if [[ "$mode" == "--contest" ]]; then
        echo -n "Preparing contest template... "
        spin 8
        echo ""
        open_nvim_anim "contest_template.cpp" "main.cpp"
    else
        # Jika bukan mode contest (start_agent biasa)
        nvim main.cpp
    fi

    exec zsh
}

# ====================================================
# MAIN EXECUTION FLOW
# ====================================================
main() {
    local mode="$1" # <--- Tangkap argumen dari terminal

    init_system

    if [ "$ONLINE" = true ]; then
        fetch_codeforces_telemetry
        fetch_clist_contests
    fi

    launch_environment "$mode" # <--- Kirim mode ke launch_environment
}

# Run program
main "$1" # <--- Kirim argumen dari luar script ke fungsi main
