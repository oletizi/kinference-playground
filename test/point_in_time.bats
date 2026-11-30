load helpers

# Kinference is alpha software, and the playground makes no claims about what
# it can or cannot do at a given version: no version-specific caveats, no
# explanations of gaps. A Kinference version appears only as a reproducibility
# label: the pins (base/pins.env and the pinned-versions table and paragraphs)
# and the "recorded on these pins" header and summary of a recorded report.

PUBLIC=(README.md demos lib scripts base site/src site/scripts site/README.md site/DESIGN.md site/astro.config.mjs)

# The lines a Kinference version may appear on, as extended regexes.
ALLOWED_VERSION_LINES=(
  'Kinference 0\.1\.0-alpha\.[0-9]+\. The model servers are simulators: every timing here is simulated'
  '== summary \(Kinference 0\.1\.0-alpha\.[0-9]+; timings are simulated\)'
  '^0\.1\.0-alpha\.[0-9]+ \(charts, image and `kinfctl`\) and llm-d-inference-sim v[0-9.]+, pinned by$'
  '^\| (Kinference \(charts, image, kinfctl\)|Gateway chart \(gateway, gateway-crds\)) \| 0\.1\.0-alpha\.[0-9]+ \|$'
  '^\| kinfctl \| 0\.1\.0-alpha\.[0-9]+ \(downloaded and checked against a pinned sha256\) \|$'
)

@test "a Kinference version appears only on pin and recorded-run labels" {
  local hits line re ok bad=""
  hits="$(git -C "$REPO_ROOT" grep -n -E 'alpha\.[0-9]' -- "${PUBLIC[@]}" ':!base/pins.env' ':!site/package-lock.json')" || true
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    ok=no
    for re in "${ALLOWED_VERSION_LINES[@]}"; do
      if printf '%s\n' "${line#*:*:}" | grep -qE -- "$re"; then ok=yes; break; fi
    done
    [ "$ok" = yes ] || bad+="$line"$'\n'
  done <<<"$hits"
  [ -z "$bad" ] || { printf 'a Kinference version outside a pin or recorded-run label:\n%s' "$bad" >&2; return 1; }
}

@test "no public file explains a Kinference gap or says what a release lacks" {
  run git -C "$REPO_ROOT" grep -n -i -E \
    'known limit|scenario is held back|held back:|semantic classification ships|release.s [A-Za-z]+ has no|cluster-wide in alpha|not yet a reliable|cannot yet' \
    -- "${PUBLIC[@]}" ':!site/package-lock.json'
  assert_status 1 || return 1
}
