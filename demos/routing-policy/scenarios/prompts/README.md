# Scenario prompts

Synthetic text written for the playground. The simulators echo prompts back and do no real inference, so the content does not matter. Only the length and the opening words do.

- `probe.txt`: a short request, used wherever a step only needs a request routed.
- `cached-long.txt`: the long prompt P of cache-vs-load. It is warmed onto one copy and then sent through the gateway. It is long enough to fill many of the simulators' 16-token cache blocks.
- `fresh-long.txt`: about as long as P, but different from its first word, so it shares no cached prefix with P. It is the control in cache-vs-load step 3.

The held-open load requests build their own prompt (`hold_busy` in `lib/scenario_measure.sh`).
