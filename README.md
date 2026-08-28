# Cooperative Treasury

*"The Aggregator Who Pays Late, In Cash, Minus a Cut" — Road to Devcon II, Build Battle Week 2, PS 3.*

A shared treasury that does what the aggregator claimed to do, honestly: a buyer's payment
splits automatically across whoever the cooperative's current members actually are, by a share
they can see and the admin can adjust — and members withdraw their own share themselves, rather
than trusting anyone to push payments out correctly.

## How a payment splits

```
Admin:  addMember(m, shareBps) / removeMember(m) / updateMemberShare(m, shareBps)
              │
              ▼
     on-chain member table (shareOf, isMember, totalShareBps)
              │
Buyer:  deposit() payable  ──▶  reverts unless totalShareBps == DENOMINATOR (10,000 bps)
              │
              ▼
     for each CURRENT member: accrued[member] += (payment + carried remainder) * shareOf[member] / DENOMINATOR
              │
     leftover (integer-division dust) ──▶ remainderPool, folded into the *next* deposit
              │
Member: withdraw()  ──▶  pays accrued[msg.sender], zeroed before the transfer
```

- **`addMember` / `removeMember` / `updateMemberShare`** — all `onlyRole(COOP_ADMIN_ROLE)`.
  Every mutation checks the resulting total against the fixed `DENOMINATOR` (10,000 basis
  points); none can push the total over it.
- **`deposit()`** (or a plain ETH transfer, via `receive()`) — reverts with `NotFullyAllocated`
  unless the member table sums to *exactly* the denominator, so no portion of a payment is ever
  implicitly owned by nobody. It **credits** each current member's `accrued` balance — it never
  sends ETH to anyone directly in the same transaction.
- **`withdraw()`** — the only function that ever moves ETH out. Each member calls it for
  themselves; their `accrued` balance is zeroed before the transfer (checks-effects-interactions)
  and the function is `nonReentrant`.
- **Removed members** are dropped from `memberList` (O(1) swap-pop) and their `shareOf` zeroed
  immediately — any deposit that splits afterward gives them nothing, and their freed share sits
  unallocated until the admin reassigns it (deposits revert until it is, rather than silently
  paying out a partial split). Removal only stops **future** accrual: `accrued[member]` itself is
  left untouched, so a removed member can still `withdraw()` whatever they had already earned
  before removal — money they're rightfully owed for past splits isn't clawed back on exit.
- **Rounding remainder**: `(payment × shareBps) / 10000` never divides evenly for every member.
  The leftover dust is tracked in `remainderPool` and automatically folded into the *next*
  deposit's split — never dropped, never arbitrarily handed to one member.

## Why this satisfies the scored checks

| # | Check | How it's satisfied |
|---|-------|---------------------|
| 1 | Shares read from an on-chain, updatable member table | `shareOf` is a plain mapping, updatable at any time via `addMember`/`updateMemberShare`; `_deposit` reads `shareOf[member]` live for every member on every call — never a constant baked into the split logic. |
| 2 | Payouts reach only currently registered members | `_deposit` iterates `memberList`, which `removeMember` keeps in sync (swap-pop) the instant a member leaves; a removed address is gone from the array and `isMember` before the next deposit ever runs. |
| 3 | Member add/remove is admin-gated | All three mutation functions carry `onlyRole(COOP_ADMIN_ROLE)`. |
| 4 | Members withdraw their own share (pull, not push) | `_deposit` only writes to `accrued[member]`; `withdraw()` is the sole function that transfers value, and only to `msg.sender`. |
| 5 | Rounding remainder is accounted for | `remainderPool` carries forward any `toSplit - distributed` dust into the next deposit's `toSplit`. |
| 6 | Member shares always sum to a fixed total | `addMember`/`updateMemberShare` both revert (`ShareExceedsDenominator`) if the total would exceed 10,000 bps; `_deposit` additionally requires `totalShareBps == DENOMINATOR` exactly before splitting anything. |
| 7 | No double withdrawal of the same payout | `accrued[msg.sender]` is zeroed before the external transfer, plus `nonReentrant`. |
| 8 | No credentials in tracked files | Deployer key and RPC URL live only in `.env` (gitignored); `.env.example` ships placeholders only. |

## Testing

```shell
forge build
forge test           # 18 example tests (checks 1–7, incl. a member-joins/leaves-mid-cycle test)
                      # + the invariant suite (19 total)
```

`test/CooperativeTreasury.t.sol` includes the deliverable's required "member joining and
leaving mid-cycle" coverage explicitly: `test_check2_memberJoiningMidCycleOnlyGetsFutureSplits`
and `test_check2_removedMemberGetsNothingFromSplitAfterRemoval`.

## Beyond-brief feature: fuzz + invariant testing

`test/CooperativeTreasury.invariant.t.sol` runs a stateful fuzz handler that drives thousands of
randomized sequences of `addMember`/`removeMember`/`updateMemberShare`/`deposit`/`withdraw`
across 6 candidate members, and checks three system-wide invariants after every call in every
run:

1. **`invariant_totalSharesNeverExceedDenominator`** — total allocated shares never exceed
   10,000 bps, across *any* reachable sequence of admin actions, not just the specific
   sequences the example tests happen to construct.
2. **`invariant_balanceCoversOutstandingLiabilities`** — the contract's ETH balance never falls
   below what it still owes (every member's unwithdrawn `accrued` balance, plus the
   `remainderPool`).
3. **`invariant_allDepositedValueIsAccountedFor`** — every wei ever deposited is either still an
   outstanding liability or was actually paid out on withdrawal — never both, never neither.

This was chosen because checks 5, 6, and 7 (rounding remainder, fixed-denominator invariant, no
double withdrawal) are exactly the properties an example test can miss if the fuzzer finds an
ordering of membership changes and deposits the author didn't think to write by hand. Actual
captured output from `forge test --match-contract Invariant -v`:

```
Ran 1 test for test/CooperativeTreasury.invariant.t.sol:CooperativeTreasuryInvariantTest
[PASS]
CooperativeTreasuryInvariantTest invariants:
[PASS] invariant_allDepositedValueIsAccountedFor
[PASS] invariant_balanceCoversOutstandingLiabilities
[PASS] invariant_totalSharesNeverExceedDenominator
 CooperativeTreasuryInvariantTest invariants (runs: 256, calls: 128000, reverts: 0)

╭----------+--------------+-------+---------+----------╮
| Contract | Selector     | Calls | Reverts | Discards |
+======================================================+
| Handler  | addMember    | 25501 | 0       | 0        |
|----------+--------------+-------+---------+----------|
| Handler  | deposit      | 25606 | 0       | 0        |
|----------+--------------+-------+---------+----------|
| Handler  | removeMember | 25591 | 0       | 0        |
|----------+--------------+-------+---------+----------|
| Handler  | updateShare  | 25539 | 0       | 0        |
|----------+--------------+-------+---------+----------|
| Handler  | withdraw     | 25763 | 0       | 0        |
╰----------+--------------+-------+---------+----------╯

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 37.18s (37.17s CPU time)
```

256 runs × 500 calls each (128,000 total calls), 0 reverts on the handler's own bounded actions,
0 invariant violations.

## Deploying to Base Sepolia

```shell
cp .env.example .env
# fill in PRIVATE_KEY (a dedicated throwaway Base Sepolia key — never a mainnet-funded key),
# BASE_SEPOLIA_RPC_URL, and optionally BASESCAN_API_KEY for verification.

forge script script/DeployCooperativeTreasury.s.sol:DeployCooperativeTreasury \
  --rpc-url base_sepolia --broadcast --verify
```

The deployer is granted both `DEFAULT_ADMIN_ROLE` and `COOP_ADMIN_ROLE` by default; set
`ADMIN_ADDRESS` to assign them elsewhere (e.g. a multisig). After deploying, the admin must add
members (summing to exactly 10,000 bps) before any `deposit()` will succeed:

```shell
cast send $TREASURY_ADDRESS "addMember(address,uint256)" $MEMBER_ADDRESS 5000 \
  --private-key $PRIVATE_KEY --rpc-url base_sepolia
```

## Project layout

```
src/CooperativeTreasury.sol              # the treasury contract
script/DeployCooperativeTreasury.s.sol   # Base Sepolia deploy script
test/CooperativeTreasury.t.sol           # per-check example tests
test/CooperativeTreasury.invariant.t.sol # beyond-brief: fuzz/invariant tests
```
