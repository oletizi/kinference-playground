# Scenario prompts

Synthetic text written for the playground. The simulators echo prompts back and do no real inference, so the content does not matter, only its length.

The size scenario (`size.sh`):

- `size-short-in.txt`, `size-long-output.txt`, `size-max-below.txt`, `size-max-at.txt`: short prompts ("size check one" and so on), sent with `max_tokens` 3, 200, 49 and 50.
- `size-long-input.txt`: 110 words, `over1` to `over110`. In a recorded run on these pins the simulator counted a prompt of this shape as 115 tokens, well over the policy's bound of 100.
- `size-input-under.txt`: 80 words, `under1` to `under80`, counted as 85 tokens in that run, well under 100.

The input steps sit about 15 tokens either side of the bound on purpose. The scenario does not read the token count the policy matched on, so it does not test the exact boundary.
