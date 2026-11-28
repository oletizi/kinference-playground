Recorded shapes the scenario library tests feed to lib/scenario.sh and
lib/findings.sh. They are test inputs, not results.

- `send-*.json`: one line as `send` prints it, one per kind of evidence
  (`send-refused-unparsed.json`: a 403 whose body named no rule).
- `gw-*.headers` / `gw-*.body`: a gateway response as curl writes it, the
  headers and body shapes Kinference 0.1.0-alpha.8 and the simulator return.

Metrics pages and provider stand-in logs are built inline by the helpers in
test/scenario_helpers.bash.
