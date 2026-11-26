load scenario_helpers

# The queue signal, warm and cache reset, each read from metrics in the shape
# the pinned simulator and Kinference report. Every assertion stands on its own line and uses a failing helper.

RUNNER="trap scn_cleanup EXIT; gw_open ctx-a"

@test "wait_queue_settled: two reads on the wanted side are settled" {
  kmetrics 1 3.5 0
  kmetrics 2 3.6 0
  scn "$RUNNER; wait_queue_settled copy-a above 2 60"
  assert_status 0
  assert_eq settled "${lines[${#lines[@]}-1]}"
}

@test "wait_queue_settled: it waits until the queue mean has crossed and stays across" {
  kmetrics 1 0 0
  kmetrics 2 1.5 0
  kmetrics 3 2.5 0
  kmetrics 4 3 0
  scn "$RUNNER; wait_queue_settled copy-a above 2 60"
  assert_eq settled "${lines[${#lines[@]}-1]}"
  assert_eq 4 "$(cat "$(curl_key GET 127.0.0.1:49001/metrics).calls")"
}

@test "wait_queue_settled: crossing without staying is changed; never crossing is timeout" {
  kmetrics 1 3 0
  kmetrics 2 1 0
  scn "$RUNNER; wait_queue_settled copy-a above 2 0"
  assert_eq changed "${lines[${#lines[@]}-1]}"
  rm -f "$(curl_key GET 127.0.0.1:49001/metrics)".*
  # Crossing on the second read of a pair is not yet settled either.
  kmetrics 1 1 0
  kmetrics 2 3 0
  scn "$RUNNER; wait_queue_settled copy-a above 2 0"
  assert_eq changed "${lines[${#lines[@]}-1]}"
  rm -f "$(curl_key GET 127.0.0.1:49001/metrics)".*
  kmetrics 1 1 0
  kmetrics 2 1 0
  scn "$RUNNER; wait_queue_settled copy-a above 2 0"
  assert_eq timeout "${lines[${#lines[@]}-1]}"
}

@test "wait_queue_settled: below means at or below the threshold, and reads the named copy" {
  kmetrics 1 5 2
  kmetrics 2 5 1.5
  scn "$RUNNER; wait_queue_settled copy-b below 2 0"
  assert_eq settled "${lines[${#lines[@]}-1]}"
}

@test "queue_still: one more pair right after a probe; any move is changed" {
  kmetrics 1 3 0
  kmetrics 2 3 0
  scn "$RUNNER; queue_still copy-a above 2"
  assert_eq settled "${lines[${#lines[@]}-1]}"
  rm -f "$(curl_key GET 127.0.0.1:49001/metrics)".*
  kmetrics 1 3 0
  kmetrics 2 2 0
  scn "$RUNNER; queue_still copy-a above 2"
  assert_eq changed "${lines[${#lines[@]}-1]}"
}

@test "the queue signal must exist for the copy: no sample is an error, not a zero" {
  answer GET 127.0.0.1:49001/metrics "kinference_index_blocks 0"
  scn "$RUNNER; wait_queue_settled copy-a above 2 0"
  assert_status 1
  assert_output_has "kinference_worker_queued_prompts_mean30s"
  assert_output_has "$IP_A:8000"
}

warm_fixtures() { # <blocks> <workers> <q-after>
  smetrics 41001 1
  smetrics 41001 2 "$3"
  answer POST 127.0.0.1:41001/v1/chat/completions '{"usage":{"prompt_tokens":805,"completion_tokens":1}}'
  answer GET 127.0.0.1:49001/metrics "kinference_index_blocks $1
kinference_index_workers $2"
}

@test "warm: verified when the index holds floor(prompt_tokens/16) blocks for one worker and the copy counted the tokens" {
  warm_fixtures 50 1 805
  scn "$RUNNER; warm copy-a '$WORK/prompt.txt'"
  assert_status 0
  assert_eq verified "${lines[${#lines[@]}-1]}"
  assert_log "curl POST http://127\.0\.0\.1:41001/v1/chat/completions rid=kpg-[^ ]*-warm-copy-a .*\"max_tokens\":1,\"stream\":false"
}

@test "warm: unverified when the index is short, another worker is indexed, or the copy did not count the prompt" {
  warm_fixtures 49 1 805
  scn "$RUNNER; warm copy-a '$WORK/prompt.txt'"
  assert_eq unverified "${lines[${#lines[@]}-1]}"
  rm -f "$STUB_FIXTURES"/curl/*
  warm_fixtures 50 2 805
  scn "$RUNNER; warm copy-a '$WORK/prompt.txt'"
  assert_eq unverified "${lines[${#lines[@]}-1]}"
  rm -f "$STUB_FIXTURES"/curl/*
  warm_fixtures 50 1 804
  scn "$RUNNER; warm copy-a '$WORK/prompt.txt'"
  assert_eq unverified "${lines[${#lines[@]}-1]}"
}

reset_fixtures() { # <blocks> <copy-b is_sleeping>
  local p
  for p in 41001 41002; do
    answer POST "127.0.0.1:$p/sleep" ""
    answer POST "127.0.0.1:$p/wake_up" ""
  done
  answer GET 127.0.0.1:41001/is_sleeping '{"is_sleeping":false}'
  answer GET 127.0.0.1:41002/is_sleeping "{\"is_sleeping\":$2}"
  answer GET 127.0.0.1:49001/metrics "kinference_index_blocks $1
kinference_index_workers 0"
}

@test "reset_caches: sleep then wake each copy; verified when both are awake and the index is empty" {
  reset_fixtures 0 false
  scn "$RUNNER; reset_caches"
  assert_status 0
  assert_eq verified "${lines[${#lines[@]}-1]}"
  assert_log "curl POST http://127\.0\.0\.1:41001/sleep"
  assert_log "curl POST http://127\.0\.0\.1:41002/wake_up"
}

@test "reset_caches: unverified when the index still holds blocks or a copy is still asleep" {
  reset_fixtures 3 false
  scn "$RUNNER; reset_caches"
  assert_eq unverified "${lines[${#lines[@]}-1]}"
  rm -f "$STUB_FIXTURES"/curl/*
  reset_fixtures 0 true
  scn "$RUNNER; reset_caches"
  assert_eq unverified "${lines[${#lines[@]}-1]}"
}

@test "reset_caches dies when a copy refuses to sleep" {
  reset_fixtures 0 false
  answer_headers POST 127.0.0.1:41002/sleep "HTTP/1.1 404 Not Found"
  scn "$RUNNER; reset_caches"
  assert_status 1
  assert_output_has "/sleep"
  assert_output_has "copy-b"
}

@test "copies_membership: each copy's pod, uid, restarts and IP" {
  scn "$RUNNER; copies_membership"
  assert_status 0
  assert_output_has "\"name\":\"$POD_A\""
  assert_output_has "\"uid\":\"uid-$POD_B\""
}
