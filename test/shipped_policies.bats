load helpers

# The scenarios refuse to run unless the policy in effect has the spec hash
# pinned for the shipped file, and the pins are the hashes of the files as
# kubectl reads them offline. The API server fills in defaults the offline
# read does not: on Kinference 0.1.0-alpha.8 the InferencePolicy CRD defaults
# a rule's route.onEmpty to Reject. A rule that leaves onEmpty out is
# therefore stored with it, the live spec hash differs from the pin, and the
# scenario refuses the shipped policy itself. So every shipped policy states
# onEmpty in every rule. (The mistakes/ files are never pinned.)

@test "every rule of every shipped policy states route.onEmpty, which the API server would otherwise default" {
  local k f missing bad=""
  k="$(command -v kubectl)" || { echo "kubectl is needed to read the shipped policies" >&2; return 1; }
  for f in "$REPO_ROOT"/demos/*/policies/*.yaml; do
    missing="$("$k" annotate --local -f "$f" -o json kinference-playground-parse- |
      jq -r '[.spec.rules[] | select(.route.onEmpty == null) | .name] | join(", ")')" || return 1
    if [ -n "$missing" ]; then bad="$bad ${f#"$REPO_ROOT"/}: $missing;"; fi
  done
  [ -z "$bad" ] || { echo "rules without route.onEmpty:$bad" >&2; return 1; }
}
