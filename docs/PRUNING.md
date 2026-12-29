# UCM 1.10 — read-only pruning audit

Run `./ucm.sh --json-audit` (or installed `ucm.sh --json-audit`) as a normal user. Python 3 is required only for this mode. No root, lock, log, cache cleanup, package operations, snapshots or service changes. The flag must be used alone.

Output is one JSON object (schema_version 1) with `mode=read_only`, `execution_supported=false`, `nvidia` and `items`. Each item reports its catalogue rule, observed presence and state, evidence, and known size in bytes (null when not cheaply available). Package sizes are dpkg Installed-Size estimates, not reclaim estimates. Direct file sizes are logical sizes; no recursive cache scans. Overlapping rules must not be summed. Missing or inaccessible probes can be unknown; absent means not observed by the listed probes, not proof of absence (e.g. portable apps).

`prune/catalog.json` defines rules, probes, colours, conditions and explicit red lock reasons. Red is always locked, yellow requires individual review, green is conditional: without positive verification the effective colour falls back to yellow. In 1.10 only observed APT download files have an inexpensive automatic verification; kernel/Snap reserve and optional-service conditions remain unverified and cannot become green by guessing. For excess kernel/Snap rules, observations list inventory but candidate state is unknown until reserve checks are implemented. Policy is advisory only; there is no apply command. Ubuntu Pro remains protected (the detached-only candidate has an effective red lock) unless a future planner independently verifies detachment.

NVIDIA detection reads PCI vendor and class. If present, a bounded nvidia-smi driver query checks NVML, compares the loaded module version, checks pending reboot and NVIDIA service health. Missing, mismatched, failed or unverifiable results block future pruning; no NVIDIA GPU is not applicable. Inspect the reason and address the problem before re-auditing. An inactive successful optional sleep service is not a failure.

The normal CLI and weekly maintenance remain unchanged. Selective execution, GUI, snapshots, privileged helper and rollback are explicitly outside 1.10.
