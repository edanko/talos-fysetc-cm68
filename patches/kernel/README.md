Drop optional local kernel patches here as `*.patch`.

`scripts/10-build-kernel.sh` applies them in lexicographic order after the
Sidero patch set, each idempotently. No patches are required for the CM68
image as published.
