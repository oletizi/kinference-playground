load additions_helpers

# Per-demo additions (lib/additions.sh) on a stub cluster that keeps state
# (test/stubs/additions/kubectl), and the base install's handling of the
# destinations they add. Every assertion stands on its own line and uses a
# failing helper (see test/helpers.bash).

@test "additions install records objects with the demo tag" {
  base_cluster
  add "additions_install ctx-a '$ALIASES'"
  assert_status 0
  local o
  o="$(owners)"
  has_line "services/kpg/alias-x model-aliases" "$o"
  has_line "deployments.apps/kpg/alias-x model-aliases" "$o"
  has_line "services/kpg/alias-y model-aliases" "$o"
  has_line "deployments.apps/kpg/alias-y model-aliases" "$o"
  has_line "$IWS/kpg/alias-x model-aliases" "$o"
  has_line "$IWS/kpg/alias-y model-aliases" "$o"
  has_line "$IWS/kpg/alias-x" "$(entries)"
  # The base install's entries carry no tag.
  lacks_line "$IWS/kpg/copy-a model-aliases" "$o"
  assert_eq 0 "$(grep -c copy-a <<<"$o" || true)"
  live deployments.apps/kpg/alias-y
}

@test "additions install adds pool destinations and records them" {
  base_cluster
  add "additions_install ctx-a '$ALIASES'"
  assert_status 0
  assert_eq "$(printf '%s\n' InferenceWorkerSet/copy-a InferenceWorkerSet/copy-b InferenceProvider/provider-standin \
    InferenceWorkerSet/alias-x InferenceWorkerSet/alias-y)" "$(dests)"
  has_line pool-destination/model-aliases/alias-x "$(entries)"
  has_line pool-destination/model-aliases/alias-y "$(entries)"
  has_line "pool-destination/model-aliases/alias-x model-aliases" "$(owners)"
  # Appended with a JSON patch; the pool is never applied again.
  assert_log "patch inferencepools.kinference.buoyant.io inference-pool -n kpg --type json -p .*\"op\":\"add\",\"path\":\"/spec/destinations/-\""
  assert_eq 0 "$(grep -c 'kind: InferencePool$' "$STUB_CALL_LOG.stdin" || true)"
  assert_log "rollout status deployment/alias-x -n kpg"
  # The waits read each object after the patch (its condition at its current
  # generation), not kubectl wait --for=condition alone.
  local patched
  patched="$(grep -n 'patch inferencepools' "$STUB_CALL_LOG" | cut -d: -f1)"
  [ "$(grep -n "get $IWS alias-y -n kpg --ignore-not-found -o json" "$STUB_CALL_LOG" | tail -n 1 | cut -d: -f1)" -gt "$patched" ]
  [ "$(grep -n 'get inferencepools.kinference.buoyant.io inference-pool -n kpg --ignore-not-found -o json' "$STUB_CALL_LOG" | tail -n 1 | cut -d: -f1)" -gt "$patched" ]
  assert_output_has "inferencepools.kinference.buoyant.io/inference-pool: ResolvedRefs (generation 3)"
  refute_log "wait --for=condition"
  add "additions_destinations ctx-a"
  assert_status 0
  assert_eq "$(printf '%s\n' pool-destination/model-aliases/alias-x pool-destination/model-aliases/alias-y)" "$output"
}

@test "removing model-aliases leaves cheaper-model and the base pool intact" {
  base_cluster
  add "additions_install ctx-a '$ALIASES' && additions_install ctx-a '$CHEAPER'"
  assert_status 0
  export STUB_POD_LINGER=2
  add "additions_remove ctx-a '$ALIASES'"
  assert_status 0
  assert_eq "$(printf '%s\n' InferenceWorkerSet/copy-a InferenceWorkerSet/copy-b InferenceProvider/provider-standin \
    InferenceWorkerSet/small-a)" "$(dests)"
  dead deployments.apps/kpg/alias-x
  dead "$IWS/kpg/alias-y"
  dead services/kpg/alias-y
  live deployments.apps/kpg/small-a
  live "$IWS/kpg/small-a"
  live "$IWS/kpg/copy-a"
  local e
  e="$(entries)"
  lacks_line pool-destination/model-aliases/alias-x "$e"
  lacks_line deployments.apps/kpg/alias-x "$e"
  has_line pool-destination/cheaper-model/small-a "$e"
  has_line deployments.apps/kpg/small-a "$e"
  has_line "$IWS/kpg/copy-b" "$e"
  assert_eq 0 "$(grep -c model-aliases <<<"$(owners)" || true)"
  # The pool's destinations go before the worker sets they name, and the
  # removal waits for the simulator pods to be gone, not just the objects.
  [ "$(grep -n 'patch inferencepools' "$STUB_CALL_LOG" | tail -n 1 | cut -d: -f1)" -lt \
    "$(grep -n "delete $IWS alias-x" "$STUB_CALL_LOG" | cut -d: -f1)" ]
  [ "$(grep -c 'get pods -n kpg -l app.kubernetes.io/name=alias-x -o json' "$STUB_CALL_LOG")" -ge 3 ]
  add "additions_present ctx-a '$CHEAPER'"
  assert_status 0
}

@test "additions remove twice is a no-op" {
  base_cluster
  add "additions_install ctx-a '$ALIASES' && additions_remove ctx-a '$ALIASES'"
  assert_status 0
  local before
  before="$(cat "$STUB_STATE")"
  : > "$STUB_CALL_LOG"
  add "additions_remove ctx-a '$ALIASES'"
  assert_status 0
  assert_output_has "nothing recorded for model-aliases"
  assert_eq "$before" "$(cat "$STUB_STATE")"
  no_changes
}

@test "additions install twice adds no duplicate destinations" {
  base_cluster
  add "additions_install ctx-a '$ALIASES'"
  assert_status 0
  : > "$STUB_CALL_LOG"
  add "additions_install ctx-a '$ALIASES'"
  assert_status 0
  assert_eq 1 "$(dests | grep -c '^InferenceWorkerSet/alias-x$')"
  assert_eq 1 "$(dests | grep -c '^InferenceWorkerSet/alias-y$')"
  assert_eq 5 "$(dests | grep -c .)"
  refute_log "patch inferencepools"
  add "additions_present ctx-a '$ALIASES'"
  assert_status 0
}

@test "partial additions install is not present" {
  base_cluster
  add "additions_install ctx-a '$ALIASES'"
  assert_status 0
  # The worker set stays recorded and live; its pool destination is gone.
  pool_with "${BASE_DESTS[@]}" '{"kind":"InferenceWorkerSet","name":"alias-x"}'
  add "additions_present ctx-a '$ALIASES'"
  assert_status 1
  assert_output_has "alias-y"
  assert_output_has "not a destination of pool inference-pool"
  assert_output_lacks "alias-x"
}

@test "additions present fails, naming them, for objects never installed" {
  base_cluster
  add "additions_present ctx-a '$CHEAPER'"
  assert_status 1
  assert_output_has "deployments.apps/kpg/small-a"
  assert_output_has "not recorded"
}

@test "scenario without its additions dies naming additions-install" {
  base_cluster
  add "SCN_CTX=ctx-a; scn_require_additions '$ALIASES'"
  assert_status 1
  assert_output_has "just demo model-aliases additions-install"
  assert_output_has "deployments.apps/kpg/alias-x"
  add "additions_install ctx-a '$ALIASES'"
  add "SCN_CTX=ctx-a; scn_require_additions '$ALIASES' && echo present"
  assert_status 0
  assert_eq present "${lines[${#lines[@]}-1]}"
}

@test "additions install refuses an object that exists unrecorded, changing nothing" {
  base_cluster
  put_object deployments.apps/kpg/small-a '{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"small-a","namespace":"kpg"}}'
  add "additions_install ctx-a '$CHEAPER'"
  assert_status 1
  assert_output_has "deployments.apps/kpg/small-a"
  no_changes
}

@test "additions install refuses an object the base install or another demo recorded" {
  base_cluster
  record_cm "$(printf '%s\n' "$(entries)" services/kpg/small-a)" "services/kpg/small-a model-aliases"
  put_object services/kpg/small-a '{"apiVersion":"v1","kind":"Service","metadata":{"name":"small-a","namespace":"kpg"}}'
  add "additions_install ctx-a '$CHEAPER'"
  assert_status 1
  assert_output_has "services/kpg/small-a is recorded for model-aliases"
  no_changes
}

@test "additions remove never removes a same-named destination of another kind" {
  base_cluster
  add "additions_install ctx-a '$CHEAPER'"
  assert_status 0
  pool_with "${BASE_DESTS[@]}" '{"kind":"InferenceWorkerSet","name":"small-a"}' \
    '{"kind":"InferenceProvider","name":"small-a","namespace":"kpg-provider"}'
  add "additions_remove ctx-a '$CHEAPER'"
  assert_status 0
  assert_eq "$(printf '%s\n' InferenceWorkerSet/copy-a InferenceWorkerSet/copy-b InferenceProvider/provider-standin \
    InferenceProvider/small-a)" "$(dests)"
}

@test "a demo with no additions directory is refused" {
  base_cluster
  add "additions_install ctx-a '$REPO_ROOT/demos/routing-policy'"
  assert_status 1
  assert_output_has "routing-policy has no additions"
}

# all_gwapi_crds: the Gateway API apply reports all three of its CRDs, so a
# rerun's preflight finds every CRD in the cluster recorded.
all_gwapi_crds() {
  local g
  g="$(printf '%s\n' customresourcedefinition.apiextensions.k8s.io/httproutes.gateway.networking.k8s.io \
    customresourcedefinition.apiextensions.k8s.io/gateways.gateway.networking.k8s.io \
    customresourcedefinition.apiextensions.k8s.io/referencegrants.gateway.networking.k8s.io \
    validatingadmissionpolicy.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io \
    validatingadmissionpolicybinding.admissionregistration.k8s.io/safe-upgrades.gateway.networking.k8s.io)"
  reply kubectl "$SSA" "$g"
}

@test "base install rerun keeps both demos' destinations" {
  all_gwapi_crds
  add "install_all ctx-a"
  assert_status 0
  assert_eq 3 "$(dests | grep -c .)"
  add "additions_install ctx-a '$ALIASES' && additions_install ctx-a '$CHEAPER'"
  assert_status 0
  add "install_all ctx-a"
  assert_status 0
  assert_eq "$(printf '%s\n' InferenceWorkerSet/copy-a InferenceWorkerSet/copy-b InferenceProvider/provider-standin \
    InferenceWorkerSet/alias-x InferenceWorkerSet/alias-y InferenceWorkerSet/small-a)" "$(dests)"
  add "additions_present ctx-a '$ALIASES' && additions_present ctx-a '$CHEAPER'"
  assert_status 0
}

@test "base install dies on an unrecorded destination" {
  base_cluster
  pool_with "${BASE_DESTS[@]}" '{"kind":"InferenceWorkerSet","name":"rogue"}'
  # The preflight's CRD listing: none yet (base_cluster records no CRDs).
  reply_nth 1 kubectl "get crd -o json" '{"items":[]}'
  add "install_all ctx-a"
  assert_status 1
  assert_output_has "InferenceWorkerSet/rogue"
  assert_eq "$(printf '%s\n' InferenceWorkerSet/copy-a InferenceWorkerSet/copy-b InferenceProvider/provider-standin \
    InferenceWorkerSet/rogue)" "$(dests)"
  no_changes
}

@test "routing-policy's additions recipes say it has none" {
  command -v just > /dev/null || skip "just is not installed"
  run just --justfile "$REPO_ROOT/demos/routing-policy/Justfile" --working-directory "$REPO_ROOT/demos/routing-policy" additions-install
  assert_status 0
  assert_output_has "routing-policy has no additions"
  run just --justfile "$REPO_ROOT/demos/routing-policy/Justfile" --working-directory "$REPO_ROOT/demos/routing-policy" additions-remove
  assert_status 0
  assert_output_has "routing-policy has no additions"
}

@test "a pool ResolvedRefs at an older generation does not satisfy the install's wait" {
  base_cluster
  stale "$POOL_KEY" 1000
  add "INSTALL_WAIT_SECONDS=0 additions_install ctx-a '$CHEAPER'"
  assert_status 1
  assert_output_has "inference-pool"
  assert_output_has "ResolvedRefs"
  assert_output_has "observedGeneration 2"
  assert_output_has "generation 3"
}

@test "a pool ResolvedRefs that reaches the current generation satisfies the install's wait" {
  base_cluster
  add "additions_install ctx-a '$CHEAPER'"
  assert_status 0
  add "additions_remove ctx-a '$CHEAPER'"
  assert_status 0
  : > "$STUB_CALL_LOG"
  # Two reads before the patch, then two stale reads in the wait, then current.
  stale "$POOL_KEY" 4
  add "additions_install ctx-a '$CHEAPER'"
  assert_status 0
  assert_eq 5 "$(json_reads inferencepools.kinference.buoyant.io inference-pool)"
}

@test "a worker set Ready at an older generation does not satisfy the install's wait or additions present" {
  base_cluster
  # small-a's worker set is created at generation 1 and reported at 0.
  stale "$IWS/kpg/small-a" 1000
  add "INSTALL_WAIT_SECONDS=0 additions_install ctx-a '$CHEAPER'"
  assert_status 1
  assert_output_has "$IWS/small-a"
  assert_output_has "Ready"
  assert_output_has "observedGeneration 0"
  assert_output_has "generation 1"
  add "additions_present ctx-a '$CHEAPER'"
  assert_status 1
  assert_output_has "worker set small-a: Ready is True at observedGeneration 0, but the worker set is at generation 1"
  stale "$IWS/kpg/small-a" 0
  add "additions_present ctx-a '$CHEAPER'"
  assert_status 0
}

@test "additions present needs the pool's ResolvedRefs at the current generation" {
  base_cluster
  add "additions_install ctx-a '$ALIASES'"
  assert_status 0
  stale "$POOL_KEY" 1000
  add "additions_present ctx-a '$ALIASES'"
  assert_status 1
  assert_output_has "pool inference-pool: ResolvedRefs is True at observedGeneration 2, but the pool is at generation 3"
  stale "$POOL_KEY" 0
  add "additions_present ctx-a '$ALIASES'"
  assert_status 0
}

@test "a pool ResolvedRefs at an older generation does not satisfy the removal's wait" {
  base_cluster
  add "additions_install ctx-a '$CHEAPER'"
  assert_status 0
  stale "$POOL_KEY" 1000
  add "INSTALL_WAIT_SECONDS=0 additions_remove ctx-a '$CHEAPER'"
  assert_status 1
  assert_output_has "ResolvedRefs"
  assert_output_has "observedGeneration 3"
  assert_output_has "generation 4"
  # Nothing past the pool patch was removed.
  live deployments.apps/kpg/small-a
}

@test "additions remove copes with a pool that lists no destinations" {
  base_cluster
  add "additions_install ctx-a '$CHEAPER'"
  assert_status 0
  put_object "$POOL_KEY" '{"apiVersion":"kinference.buoyant.io/v1alpha1","kind":"InferencePool","metadata":{"name":"inference-pool","namespace":"kpg","generation":5},"spec":{}}'
  add "additions_remove ctx-a '$CHEAPER'"
  assert_status 0
  dead deployments.apps/kpg/small-a
}
