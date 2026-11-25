Recorded shapes the scenario library tests feed to lib/scenario.sh and
lib/findings.sh. They are test inputs, not results.

- `send-*.json`: one line as `send` prints it, one per kind of evidence.
- `gw-*.headers` / `gw-*.body`: a gateway response as curl writes it, the
  headers and body shapes Kinference 0.1.0-alpha.8 and the simulator return.
- `kinference-*.metrics` / `sim-*.metrics`: excerpts of Kinference's admin
  `/metrics` page and a simulator copy's `/metrics` page.
