# V2 plan

Written before V2 was built and not maintained since. See [architecture.md](architecture.md) for what exists.

## Why

- A loss in a strategy only hits the price once somebody reports it. Until then the first ones out are paid in full.
- The fee is charged on every reported gain. Lose 100, win 100 back, and depositors have paid a fee for nothing.
- When strategies are illiquid, withdrawals revert and users have to keep retrying.

## Scope

1. Value strategies at `min(debt, totalAssets)` in the share price.
2. Performance fee against a high-water mark, plus a management fee.
3. Withdrawal queue as a separate contract, roles taken from the vault.
4. Same proxy, storage appended.

## Open questions

- Should a queued request keep earning? Simplest is yes, the shares are just parked.
- Do we want `requestRedeem` with a permit, to save the approval? Later.
- An exit fee for instant withdrawals (5 bps?) to reward people who use the queue. Not in the first cut.
- Retire V1 from the repo once every vault is upgraded? The upgrade tests need it, so probably never.
