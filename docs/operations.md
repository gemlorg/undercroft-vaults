# Operations

## Roles

All roles live in the vault. The queue and the strategies ask the vault.

| Role                 | Can                                                                                      |
| -------------------- | ---------------------------------------------------------------------------------------- |
| `DEFAULT_ADMIN_ROLE` | add, retire and write off strategies, set limits, fees and periods, unpause, grant roles |
| `UPGRADER_ROLE`      | upgrade the vault and the queue                                                          |
| `STRATEGIST_ROLE`    | move funds between idle and strategies, set the withdrawal order                         |
| `KEEPER_ROLE`        | `report`, `compound`, `process`                                                          |
| `GUARDIAN_ROLE`      | pause                                                                                    |

The deploy script only sets the admin. Grant the rest from there. Admin and upgrader can take everything, so on any
network that matters they belong behind a multisig and a timelock.

## Routine

1. `compound(minAssetsOut)` on the money market strategy, when there are enough rewards to be worth it. Get
   `minAssetsOut` from a quote.
2. `report` for each strategy.
3. `process` on the queue.

`scripts/report.ts` does 2 and 3:

```sh
VAULT_ADDRESS=0x... npx hardhat run scripts/report.ts --network live
```

## Strategies

- **Add**: deploy it with the vault's address, then `addStrategy(strategy, debtLimit)`. There can be at most eight,
  because every deposit and withdrawal asks each strategy for its value.
- **Retire**: `retireStrategy` reports it, stops new allocations and pulls out what is liquid. If something is left, call
  it again later. The strategy leaves the list when its debt is zero.
- **Write off**: `writeOffStrategy` is for a strategy that reverts, which blocks the whole vault. The full debt becomes a
  loss right away. If the strategy comes back, add it again and report it. What it holds is then booked as a gain. Set the
  deposit cap to zero until that gain has been released, or newcomers get a share of it.

## Pausing

`pause` stops deposits, withdrawals, allocations and queue processing. Claims on filled requests and cancellations still
work. Fees keep accruing.

## Upgrading a V1 vault

```sh
VAULT_ADDRESS=0x... npx hardhat run scripts/upgrade-to-v2.ts --network live
```

The script deploys the queue and upgrades with `initializeV2` in the same transaction. Do not upgrade without that call:
the vault would run V2 code with a high-water mark of zero. The signer needs the admin role.

## Parameters

| Setting              | Default | Range             | Setter                  |
| -------------------- | ------- | ----------------- | ----------------------- |
| Performance fee      | 10 %    | 0 to 30 %         | `setFees`               |
| Management fee       | 1 %     | 0 to 5 % a year   | `setFees`               |
| Profit unlock period | 3 days  | 1 hour to 30 days | `setProfitUnlockPeriod` |
| Deposit cap          | 10 m    | any               | `setDepositCap`         |
| Smallest request     | 10      | any               | `setMinRequestShares`   |
