# Lessons learned

General lessons from about 20 architecture decisions made while building one working setup (December 2026).
Each one cost at least an hour to find. Versions matter: OpenClaw 2026.12.14–16, lume 0.3.14, Ubuntu 24.04, macOS 26.

## Reliability
1. **A list of model names is not redundancy.** Two "different" models can sit on the same hosted backend and fail
   together. Each fallback must run on a different backend, and you must prove failover by breaking the primary on
   purpose.
2. **Some provider failures don't trigger failover.** A degraded hosted model answered HTTP 400, which OpenClaw
   classed as a malformed request and showed to the user instead of falling back. Only an active probe catches it.
3. **Prove a model answers, not that a process runs.** A "brain check" sends one real completion through the normal
   chain with a random nonce, a few times a day, from outside the VM. It reports which model answered.
4. **Bound hangs with provider timeouts, not run budgets.** The run budget covers one model attempt including its
   whole tool loop; lowering it kills long tasks. The provider timeout bounds waiting, not answer length. A timed-out
   request is retried a few times before failover, so one hang costs about 3× the timeout.
5. **Free pools queue.** A free model sometimes waited 90–100 s for the first token. Give that provider a longer
   timeout rather than falling through to a model that hangs more often.
6. **Reasoning models can trip idle timeouts.** Silent thinking before the first token looked like a stall. Turn
   thinking off for fallbacks.
7. **"Active" is not "ready".** systemd reported the gateway active about 15 s before it was ready. A migration
   rolled itself back because its checks ran 7 s too early. Wait for the service's own ready signal, then retry a
   limited number of times, and print every check result when one fails.

## Security
8. **Least privilege beats a long deny list.** A separate runtime user without sudo, a shell-free tool allowlist and
   file tools jailed to the workspace did more than any rule in a prompt.
9. **List only real tools.** Our allowlist once named 20 tools that didn't exist. It looked strict and gave the
   assistant no real memory-save tool.
10. **Light models ignore rules; build limits into the system.** A light model overwrote a memory file despite a
    rule, and got around a refused write by writing elsewhere. Now: "a tool error is final", plus a memory snapshot
    timer the assistant can't reach.
11. **Judge tests by file state, not by the model's words.** A model may report success that didn't happen.
12. **Close the VM console port with pf.** lume opens a VNC console on all interfaces, and the macOS Application
    Firewall didn't close it for us. A pf anchor that allows the port on loopback only did. Lume 0.6.0 and later can switch the console off instead
    (`--vnc disabled`, not tested by us; see operations.md).
13. **Use a targeted AppArmor profile, not a global switch.** Chromium needs unprivileged user namespaces. Granting
    only Chromium that (Ubuntu's own browser pattern) keeps the restriction for everything else.
14. **Keys out of the config, and out of the backups.** Every config backup and archive used to carry plaintext
    keys. Move them to a private SecretRef file outside the backed-up folder. Write new keys with hidden input, test
    a new key before storing it, and never restore a bot token that was already revoked.
15. **Provider keys must not equal a model vendor prefix.** `nvidia/nvidia/model` style doubling broke model
    overrides. Name the provider `nim`, not `nvidia`.

## Operations
16. **No automatic updates.** A plugin tried to update itself at every start. Updates now only run inside a short
    maintenance window, from a script that verifies the package, backs up, checks and rolls back.
17. **Rollbacks run once, in the main shell.** An `ERR` trap with `set -E` also fires inside command substitutions;
    parallel rollbacks once caused a 30-minute outage.
18. **Dry runs must use the real script's shell options**, or they hide bugs (ours never passed a required argument).
19. **macOS restarts end the VM uncleanly**, before any app hook can run (we tested a quit-guard app; it got the
    signal 8 s too late). Make the guest boot unattended after a dirty stop instead.
20. **Fewer scheduled jobs.** Free quotas run out fast. Cutting from ~225 to ~42 model calls a day made the
    fallbacks usable when they were needed.
21. **Check who owns `/usr/local`.** The official Node.js archive stores uid 1001. Unpacked as root before the runtime
    user existed, it later "belonged" to that user (also uid 1001), who could have replaced programs that root runs.

## Voice replies
22. **A model can break voice replies with a malformed tag.** With TTS directives enabled, a model wrote
    `[[tts:voice-name]]reply[[/tts:voice-name]]`. A tag body without `=` is treated as "speak this text", so only the
    voice name was spoken (too short, skipped silently) and shown. Fix: `tts.modelOverrides.enabled=false` (the
    prompt stops advertising tags) and one plain line in the rules: "write voice replies as plain text".
23. **Automatic TTS plus a `tts` tool gives two voice notes.** With `tts.auto: "inbound"`, OpenClaw speaks the reply to
    a voice note. If the model also calls the `tts` tool, the same text is sent twice, and a rule in the prompt didn't
    stop a light model. Fix: leave `tts` out of `tools.allow`. For speech from text, type `/tts audio <text>`.
