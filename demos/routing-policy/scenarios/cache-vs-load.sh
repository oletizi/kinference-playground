#!/usr/bin/env bash
# cache-vs-load: whether a cached prefix moves Kinference's choice, and how
# the busy rule overrides it. Run it with: just run cache-vs-load
#
#   1. Both copies idle, caches reset. Copy A is warmed directly (not through
#      the gateway) with a long prompt P. P is sent through the gateway:
#      expected A.
#   2. Caches reset. Copy B is warmed directly with P. P is sent through the
#      gateway: expected B.
#   3. A fresh prompt with no cached prefix, both idle: the control, showing
#      where requests go with no cache advantage.
#   4. Copy A warm with P and loaded past the queue limit, B cold and idle:
#      P goes to B (the busy rule excluding a warm copy).
#   5. Copy A warm and lightly loaded (below the limit, so both copies stay
#      eligible), B cold and idle: which copy Kinference picks.
#
# Steps 1 and 2 decide the capability finding "cache steered the choice"
# (classify_cache_finding): demonstrated only if both follow the warm copy
# with every reset and warm verified, both copies idle before each step, and
# pool membership unchanged. Step 4 is a required check. Steps 3 and 5 are
# observations, reported and never scored. Each warm is verified before any
# load is held on that copy.
#
# Usage: cache-vs-load.sh <kube-context>

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prelude.sh"
trap scn_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

P="$SCN_PROMPTS/cached-long.txt"
FRESH="$SCN_PROMPTS/fresh-long.txt"
THR="$SCN_QUEUE_THRESHOLD"
TENANT=research
# Step 5's light load: with one request running at a time on a copy, two
# held requests leave one waiting, below the limit of more than THR.
LIGHT_REQUESTS=2

scn_header cache-vs-load "$SCN_CTX"
gw_open "$SCN_CTX"
m0="$(copies_membership)" || exit 1

# cache_step <n> <copy>: steps 1 and 2. Leaves the step's precondition
# states in CS_PRE and its send result in CS_SEND.
cache_step() {
  local n="$1" copy="$2" ia ib r w why
  echo "-- step $n: caches reset, $copy warmed directly with P, P sent through the gateway"
  ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
  ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
  r="$(reset_caches)" || exit 1
  w="$(warm "$copy" "$P")" || exit 1
  CS_SEND="$(send "step-$n" "$TENANT" "$P")" || exit 1
  CS_PRE=("copy-a idle=$ia" "copy-b idle=$ib" "caches reset=$r" "$copy warm=$w")
  scn_pre_line "${CS_PRE[@]}"
  why="$(scn_why "only $copy held P's prefix in Kinference's cache index, and both copies were idle and eligible; the policy picks the copy with the lower predicted time to first token" "${CS_PRE[@]}")" || exit 1
  scn_step finding-input "$n" "$copy (the warm copy)" "$CS_SEND" "$why" policy-reading
}

cache_step 1 copy-a
pre_1=("${CS_PRE[@]}"); s_1="$CS_SEND"
cache_step 2 copy-b
pre_2=("${CS_PRE[@]}"); s_2="$CS_SEND"
m1="$(copies_membership)" || exit 1
same=no
if [ "$m0" = "$m1" ]; then same=yes; fi
pre="$(scn_preconds "${pre_1[@]}" "${pre_2[@]}")" || exit 1
verified=unverified
if [ "$pre" = settled ]; then verified=verified; fi
f="$(classify_cache_finding "$s_1" "$s_2" "$same" "$verified")" || exit 1
d1="$(scn_served_copy "$s_1")" || exit 1
d2="$(scn_served_copy "$s_2")" || exit 1
echo "finding: cache steered the choice: $f (step 1 went to $d1, step 2 to $d2; pool membership unchanged: $same; resets, warms and idle waits: $verified)"
scn_finding "cache steered the choice (cache-vs-load steps 1 and 2)" "$f"

echo "-- step 3: the control: a fresh prompt with no cached prefix, both copies idle"
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
r="$(reset_caches)" || exit 1
pre=("copy-a idle=$ia" "copy-b idle=$ib" "caches reset=$r")
scn_pre_line "${pre[@]}"
s3="$(send step-3 "$TENANT" "$FRESH")" || exit 1
why="$(scn_why "no copy held any of the prompt's prefix, so this shows where a request goes with no cache advantage" "${pre[@]}")" || exit 1
scn_step control 3 "no particular copy (the control)" "$s3" "$why" policy-reading

echo "-- step 4: copy-a warm with P and busy, copy-b cold and idle"
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
r="$(reset_caches)" || exit 1
w="$(warm copy-a "$P")" || exit 1
hold_busy copy-a "$SCN_BUSY_REQUESTS"
a_pre="$(wait_queue_settled copy-a above "$THR" "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
s4="$(send step-4 "$TENANT" "$P")" || exit 1
a_post="$(queue_still copy-a above "$THR")" || exit 1
b_post="$(queue_still copy-b below "$THR")" || exit 1
pre=("copy-a idle at start=$ia" "copy-b idle at start=$ib" "caches reset=$r" "copy-a warm=$w"
  "copy-a above $THR before=$a_pre" "copy-b idle before=$b_pre"
  "copy-a above $THR after=$a_post" "copy-b at or below $THR after=$b_post")
scn_pre_line "${pre[@]}"
v4="$(scn_verdict copy-b "$s4" "${pre[@]}")" || exit 1
why="$(scn_why "copy-a held P's prefix but had more than $THR queued prompts, so avoid-busy-replicas dropped it; copy-b was the only copy left" "${pre[@]}")" || exit 1
scn_step "$v4" 4 "copy-b (the cold, idle copy)" "$s4" "$why" policy-reading
scn_required "cache-vs-load step 4: the warm copy is busy, P goes to the cold idle copy" "$v4"
release_busy copy-a

echo "-- step 5: copy-a warm with P and lightly loaded, copy-b cold and idle (an observation, not scored)"
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
ib="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
r="$(reset_caches)" || exit 1
w="$(warm copy-a "$P")" || exit 1
hold_busy copy-a "$LIGHT_REQUESTS"
a_load="$(wait_queue_settled copy-a above 0 "$SCN_BUSY_SETTLE_TIMEOUT")" || exit 1
a_elig="$(wait_queue_settled copy-a below "$THR" "$SCN_BELOW_SETTLE_TIMEOUT")" || exit 1
b_pre="$(wait_idle copy-b "$SCN_IDLE_TIMEOUT")" || exit 1
s5="$(send step-5 "$TENANT" "$P")" || exit 1
a_load_post="$(queue_still copy-a above 0)" || exit 1
a_elig_post="$(queue_still copy-a below "$THR")" || exit 1
b_post="$(queue_still copy-b below "$THR")" || exit 1
pre=("copy-a idle at start=$ia" "copy-b idle at start=$ib" "caches reset=$r" "copy-a warm=$w"
  "copy-a above 0 before=$a_load" "copy-a at or below $THR before=$a_elig" "copy-b idle before=$b_pre"
  "copy-a above 0 after=$a_load_post" "copy-a at or below $THR after=$a_elig_post" "copy-b at or below $THR after=$b_post")
scn_pre_line "${pre[@]}"
why="$(scn_why "both copies were eligible: copy-a held P's prefix with a light queue, copy-b was cold and idle; the policy picks the lower predicted time to first token, and how Kinference weighs cache against load is what this step observes" "${pre[@]}")" || exit 1
scn_step observation 5 "no scored outcome (an observation)" "$s5" "$why" policy-reading
d5="$(scn_served_copy "$s5")" || exit 1
p5="$(scn_preconds "${pre[@]}")" || exit 1
if [ "$p5" = settled ] && [ "$d5" != unknown ]; then
  obs="observed: Kinference picked $d5 (reported, not scored; whether it supports the 'balancing cache and load' claim is the user's decision)"
else
  obs="inconclusive (preconditions: $p5, destination: $d5)"
fi
echo "observation: $obs"
scn_finding "step 5: cache against light load (cache-vs-load step 5)" "$obs"
release_busy copy-a
ia="$(wait_idle copy-a "$SCN_IDLE_TIMEOUT")" || exit 1
echo "end: copy-a idle after the light load: $ia"

rc=0
scn_summary || rc=$?
exit "$rc"
