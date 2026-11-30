# Scenario prompts

Synthetic text written for the playground. The simulators echo prompts back and do no real inference, so the content does not matter, only its length and that no two steps share it.

The simple-prompts scenario (`simple-prompts.sh`):

- `simple-short.txt`: a short prompt, "simple prompt check one", sent as one user turn (step 1).
- `simple-conversation.messages.json`: a five-turn conversation (user, assistant, user, assistant, user), 60 words per turn, `conva1` to `conva300` (step 2).
- `other-tenant-conversation.messages.json`: the same shape, `convb1` to `convb300`, sent from tenant `research` (step 3).

A `.messages.json` file is a JSON array of `{role, content}` turns, sent as the request's messages (`send` in `lib/scenario.sh`). No word appears in more than one step's prompt.
