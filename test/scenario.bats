load scenario_helpers

# Every assertion stands on its own line and uses a failing helper (see
# test/helpers.bash): under bash 3.2 a mid-test [[ ]] cannot fail a test.

RUNNER="trap scn_cleanup EXIT"

@test "gw_open dies naming GATEWAY_LOCAL_PORT and the port when a listener holds it" {
  command -v python3 > /dev/null || { echo "this test needs python3 to hold a real listener on a port (bash cannot listen)" >&2; return 1; }
  GW_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
  python3 -c 'import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(64); time.sleep(60)' "$GW_PORT" &
  LISTENER_PID=$!
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if (: <>"/dev/tcp/127.0.0.1/$GW_PORT") 2>/dev/null; then break; fi
    sleep 0.2
  done
  scn "$RUNNER; gw_open ctx-a"
  assert_status 1
  assert_output_has "GATEWAY_LOCAL_PORT"
  assert_output_has "port $GW_PORT"
  refute_log "port-forward"
}

@test "gw_open dies naming GATEWAY_LOCAL_PORT when kubectl cannot listen on it" {
  GW_PORT=18555
  export STUB_PF_BUSY=18555
  scn "$RUNNER; gw_open ctx-a"
  assert_status 1
  assert_output_has "GATEWAY_LOCAL_PORT=18555"
  assert_output_has "address already in use"
}

@test "gw_open forwards the gateway, both copies, the provider stand-in and Kinference's admin port" {
  scn "$RUNNER; gw_open ctx-a; echo gw=\$(_scn_port gateway) a=\$(_scn_port copy-a) p=\$(_scn_port provider) admin=\$(_scn_port admin)"
  assert_status 0
  assert_output_has "gw=$GW_PORT a=41001 p=41003 admin=49001"
  assert_log "-n kpg-provider port-forward --address 127\.0\.0\.1 svc/provider-standin :8000"
  assert_log "port-forward --address 127\.0\.0\.1 svc/kinference-gw-gatewayd $GW_PORT:8080"
  assert_log "-n kpg port-forward --address 127\.0\.0\.1 svc/copy-b :8000"
  assert_log "-n kpg port-forward --address 127\.0\.0\.1 svc/kinference :9001"
}

@test "gw_open refuses to start forwards unless the runner's EXIT trap calls scn_cleanup" {
  scn "gw_open ctx-a"
  assert_status 1
  assert_output_has "scn_cleanup"
  refute_log "port-forward"
}

@test "the library leaves a caller's EXIT trap in place" {
  scn "trap 'scn_cleanup; echo caller-trap-ran' EXIT; gw_open ctx-a; hold_busy copy-a 2; release_busy copy-a; gw_close; trap -p EXIT"
  assert_status 0
  assert_output_has "trap -- 'scn_cleanup; echo caller-trap-ran' EXIT"
  assert_output_has "caller-trap-ran"
}

@test "a failure after gw_open and hold_busy stops every forward and held request" {
  scn "$RUNNER; gw_open ctx-a; hold_busy copy-a 3; stub-held 3; die 'scenario step failed'"
  assert_status 1
  assert_output_has "scenario step failed"
  assert_eq 5 "$(grep -c . "$STUB_PF_PIDS")"
  assert_eq 3 "$(grep -c . "$STUB_HOLD_PIDS")"
  all_dead "$STUB_PF_PIDS"
  all_dead "$STUB_HOLD_PIDS"
}

@test "release_busy stops that copy's held requests only" {
  scn "$RUNNER; gw_open ctx-a; hold_busy copy-a 2; hold_busy copy-b 2; stub-held 4; release_busy copy-a; stub-held 4 -busy-"
  assert_status 0
  assert_output_lacks "-busy-copy-a-1"
  assert_output_lacks "-busy-copy-a-2"
  assert_output_has "-busy-copy-b-1"
  assert_output_has "-busy-copy-b-2"
}

@test "hold_busy sends held-open, non-streamed requests straight to the copy's Service" {
  scn "$RUNNER; gw_open ctx-a; hold_busy copy-b 2; stub-held 2"
  assert_status 0
  assert_log "curl POST http://127\.0\.0\.1:41002/v1/chat/completions rid=kpg-[^ ]*-busy-copy-b-1 .*\"max_tokens\":300,\"stream\":false"
  assert_log "rid=kpg-[^ ]*-busy-copy-b-2 "
}

@test "hold_busy refuses to run in a subshell, where its requests would outlive it untracked" {
  scn "$RUNNER; gw_open ctx-a; x=\"\$(hold_busy copy-a 2)\""
  assert_status 1
  assert_output_has "subshell"
}

@test "send: the x-inference-pod header names the destination; the request carries an id and the tenant" {
  answer_file POST "$GW" "$TRACES/gw-copy-b.body" "$TRACES/gw-copy-b.headers"
  scn "$RUNNER; gw_open ctx-a; send step-2 research '$WORK/prompt.txt'"
  assert_status 0
  assert_eq copy-b "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"
  assert_eq 200 "$(jq -r .status <<<"${lines[${#lines[@]}-1]}")"
  assert_eq step-2 "$(jq -r .id <<<"${lines[${#lines[@]}-1]}")"
  assert_eq "" "$(jq -r .rule <<<"${lines[${#lines[@]}-1]}")"
  assert_log "curl POST http://127\.0\.0\.1:$GW_PORT/v1/chat/completions rid=kpg-[^ ]*-step-2 tenant=research "
}

@test "send: a .messages.json prompt file is sent as the request's messages, turn for turn" {
  answer_file POST "$GW" "$TRACES/gw-copy-b.body" "$TRACES/gw-copy-b.headers"
  printf '[{"role":"user","content":"one two"},{"role":"assistant","content":"three"},{"role":"user","content":"four"}]\n' \
    > "$WORK/turns.messages.json"
  scn "$RUNNER; gw_open ctx-a; send step-4 research '$WORK/turns.messages.json'"
  assert_status 0 || return 1
  assert_eq '{"model":"sim-model","messages":[{"role":"user","content":"one two"},{"role":"assistant","content":"three"},{"role":"user","content":"four"}],"max_tokens":3,"stream":true}' \
    "$(grep -F 'rid=kpg-' "$STUB_CALL_LOG" | grep -F -- '-step-4 ' | sed 's/.* data=//' | jq -c .)" || return 1
  printf '[{"role":"user"}]\n' > "$WORK/bad.messages.json"
  scn "$RUNNER; gw_open ctx-a; send step-5 research '$WORK/bad.messages.json'"
  assert_status 1 || return 1
  assert_output_has "is not a JSON array of {role, content} turns"
}

@test "send: a 403 naming the rule is a refusal that reached no destination" {
  answer_file POST "$GW" "$TRACES/gw-refused.body" "$TRACES/gw-refused.headers"
  scn "$RUNNER; gw_open ctx-a; send step-3 research '$WORK/prompt.txt'"
  assert_status 0
  assert_eq none "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"
  assert_eq 403 "$(jq -r .status <<<"${lines[${#lines[@]}-1]}")"
  assert_eq sensitive-workloads-stay-local "$(jq -r .rule <<<"${lines[${#lines[@]}-1]}")"
}

@test "send: without per-request evidence the destination is unknown, never guessed" {
  answer_headers POST "$GW" "HTTP/1.1 200 OK" "content-type: text/event-stream"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_eq unknown "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"

  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: someone-else-123"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_eq unknown "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"

  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: copy-a-7459d55ddc-x9l7s" "x-inference-namespace: other-ns"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_eq unknown "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"

  answer_headers POST "$GW" "HTTP/1.1 403 Forbidden"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_eq unknown "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"
  assert_eq "" "$(jq -r .rule <<<"${lines[${#lines[@]}-1]}")"

  answer_headers POST "$GW" "HTTP/1.1 503 Service Unavailable"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_eq unknown "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"
}

@test "send: a 403 whose body names no rule is logged with its body and stays unknown" {
  answer_headers POST "$GW" "HTTP/1.1 403 Forbidden"
  answer POST "$GW" "forbidden by some other wording"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_status 0
  assert_eq unknown "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"
  assert_output_has "does not match Kinference's recorded refusal shape"
  assert_output_has "forbidden by some other wording"
}

@test "send: with SCN_EVIDENCE_DIR set, each response's headers and body are kept" {
  answer_file POST "$GW" "$TRACES/gw-refused.body" "$TRACES/gw-refused.headers"
  scn "$RUNNER; gw_open ctx-a; SCN_EVIDENCE_DIR='$WORK/evidence'; send step-3 research '$WORK/prompt.txt'"
  assert_status 0
  local rid
  rid="$(jq -r .request_id <<<"${lines[${#lines[@]}-1]}")"
  assert_file "$WORK/evidence/$rid.headers"
  assert_file "$WORK/evidence/$rid.body"
  assert_eq "$(cat "$TRACES/gw-refused.body")" "$(cat "$WORK/evidence/$rid.body")"
}

@test "send: the provider stand-in is recognised by its pod name and namespace" {
  answer_headers POST "$GW" "HTTP/1.1 200 OK" "x-inference-pod: provider-standin-654899f8c-jrg5z" "x-inference-namespace: kpg-provider"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_eq provider "$(jq -r .destination <<<"${lines[${#lines[@]}-1]}")"
}

@test "send dies when the gateway forward is not open or the request fails" {
  scn "send s research '$WORK/prompt.txt'"
  assert_status 1
  assert_output_has "gw_open"
  scn "$RUNNER; gw_open ctx-a; send s research '$WORK/prompt.txt'"
  assert_status 1
  assert_output_has "request kpg-"
}

@test "report_line: a policy reading is labelled 'per the policy:'; Kinference's own report is not" {
  scn "report_line 2 copy-b '$(cat "$TRACES/send-copy-b.json")' 'copy-a had more than 2 queued prompts' policy-reading"
  assert_status 0
  assert_output_has "per the policy: copy-a had more than 2 queued prompts"
  assert_output_has "expected copy-b"
  assert_output_has "got copy-b (HTTP 200)"
  scn "report_line 3 refused:sensitive-workloads-stay-local '$(cat "$TRACES/send-refused.json")' '' kinference"
  assert_status 0
  assert_output_lacks "per the policy:"
  assert_output_has "Kinference reported: every candidate was excluded by rule \`sensitive-workloads-stay-local\`"
  assert_output_has "rule sensitive-workloads-stay-local"
  scn "report_line 3 local '$(cat "$TRACES/send-copy-a.json")' because guess"
  assert_status 1
  assert_output_has "source must be kinference or policy-reading"
}

@test "report_line: Kinference's clause comes from the 403's rule; caller text stays a policy reading" {
  scn "report_line 3 refused:sensitive-workloads-stay-local '$(cat "$TRACES/send-refused.json")' 'both copies had more than 2 queued prompts' kinference"
  assert_status 0
  assert_output_has "Kinference reported: every candidate was excluded by rule \`sensitive-workloads-stay-local\` (per the policy: both copies had more than 2 queued prompts)"
}

@test "report_line: a kinference line for a served request stops the run" {
  scn "report_line 2 copy-b '$(cat "$TRACES/send-copy-b.json")' 'it avoided the busy copy' kinference; echo still-running"
  assert_status 1
  assert_output_has "source kinference needs a 403 whose body named a rule"
  assert_output_lacks "Kinference reported:"
  assert_output_lacks "still-running"
  scn "report_line 3 refused:x '$(cat "$TRACES/send-refused-unparsed.json")' '' kinference"
  assert_status 1
  assert_output_has "Kinference reported no reason"
}
