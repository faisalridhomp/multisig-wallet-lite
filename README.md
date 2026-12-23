# multisig-wallet-lite

A minimal m-of-n multisignature wallet in Solidity with Foundry, written
from scratch. No external dependencies — not even forge-std (the tests
declare the few cheatcodes they use themselves).

## How it works

1. Deploy with a fixed owner list and a threshold, e.g. 2-of-3.
2. Any owner `submit(to, value, data)`s a transaction. Submitting does
   **not** auto-confirm — confirmations are always explicit.
3. Owners `confirm(txId)` (and can `revoke(txId)` while it's still pending).
4. Once confirmations reach the threshold, **anyone** can `execute(txId)` —
   the authorisation is the confirmations, not the caller.
5. The wallet holds ETH via `receive()` and can forward value + arbitrary
   calldata, so it can both pay addresses and call contracts.

Safety details that are in there:

- Marked executed *before* the external call, so it can't be executed twice
  or reentered; if the call fails, the whole thing reverts and the
  transaction stays pending and retryable (e.g. after funding the wallet).
- Constructor rejects zero/oversized thresholds, duplicate owners, and the
  zero address.
- Custom errors throughout (`ThresholdNotMet(have, need)`, `NotOwner`, …).

## Run it

```bash
forge test        # 14 tests
forge test -vv    # with logs/gas
```

Requires Foundry. Solidity 0.8.26 is pinned in `foundry.toml`.

## Test results

Verified locally with forge 1.9.0:

```
Ran 1 test suite: 14 tests passed, 0 failed, 0 skipped
```

Coverage includes the full submit → confirm → execute flow (ETH transfer and
arbitrary calldata with value), executing below quorum (0 and 1 of 2
confirmations), revoke dropping back below threshold and re-confirming,
non-owner rejection, double-confirm, double-execute, and a failing target
call leaving the transaction pending.

## Limitations — read before copying

- **Not audited. Learning/portfolio code, not production code.** For real
  funds use a battle-tested wallet like Safe.
- The owner set and threshold are fixed at deployment — no add/remove owner,
  no threshold change (a real multisig usually allows this via a self-call).
- No off-chain signature collection (EIP-712/`ecrecover` approvals); every
  confirmation is an on-chain transaction.
- No batching, no ERC-20-specific helpers (token transfers go through
  generic calldata, which works fine but is less ergonomic).
