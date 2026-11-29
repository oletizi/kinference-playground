# Scenario prompts

Synthetic text written for the playground. The simulators echo prompts back and do no real inference, so the content does not matter, only its length.

The size scenario (`size.sh`):

- `size-short-in.txt`, `size-long-output.txt`, `size-max-below.txt`, `size-max-at.txt`: short prompts ("size check one" and so on), sent with `max_tokens` 3, 200, 49 and 50.
- `size-long-input.txt`: 110 words, `over1` to `over110`. In a recorded run on these pins the simulator counted a prompt of this shape as 115 tokens, well over the policy's bound of 100.
- `size-input-under.txt`: 80 words, `under1` to `under80`, counted as 85 tokens in that run, well under 100.

The input steps sit about 15 tokens either side of the bound on purpose. Kinference's own token count for a request is not observable, so the scenario does not test the exact boundary.

The budget scenario (`budget.sh`):

- `budget-1.txt` to `budget-3.txt`: "budget check b1-standard-busy", "budget check b2-all-busy" and "budget check b3-small-busy", one per step, each sent with `max_tokens` 3. The 404 ms budget was set for these prompts on these pins. The predictions include the prompt's prefill, so a different prompt can move a prediction across the budget.

The holds' requests and the log markers build their own prompts (`hold_busy` in `lib/scenario_measure.sh`, `sim_mark` in `lib/scenario_checks.sh`).
