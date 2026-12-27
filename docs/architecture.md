# Architecture

```
 depositor ──deposit / redeem──▶ UndercroftVault ──invest / withdraw──▶ strategy ──▶ money market, other vault
     │                             ▲        ▲
     │                             │        └── report, allocate (keeper, strategist)
     └──requestRedeem / claim──▶ WithdrawalQueue ◀── process (keeper)
```

The vault and the queue are UUPS proxies. Strategies are plain contracts that belong to one vault. To change a strategy
you retire it and add another one.

## Accounting

The vault holds some of its asset itself (_idle_) and has lent the rest to strategies. What it lent to a strategy is
that strategy's _debt_, and `totalDebt` is the sum.

```
totalAssets = idle + totalDebt - max(lockedProfit, unrealisedLoss)
```

**Gains** count once a keeper calls `report`. The strategy's debt goes up to what it holds now, and the difference is
added to _locked profit_. Locked profit is released in a straight line over `profitUnlockPeriod`, three days by default.
Without the lock somebody could deposit right before a report and leave right after it with yield they did not earn.

Every report that books a gain or a loss starts a new period for everything that is locked at that moment. With frequent
reports the last part of an old gain therefore arrives later than three days after it was booked.

**Losses** count at once. If a strategy is worth less than its debt, the difference lowers `totalAssets` in the same
block, before any report. Otherwise whoever withdraws first would leave the loss to the rest. Locked profit absorbs a
loss before depositors do. A report that books a gain in one strategy also books the pending losses of all the others.

## Fees

Fees are paid in new shares for `feeRecipient`. They are settled before anything that changes the supply or the price,
and all `preview*` and `convertTo*` functions already include what is owed.

- **Management fee**: a yearly percentage of `totalAssets`, charged by the second.
- **Performance fee**: a percentage of what the share price gains above its highest level so far (`highWaterMark`). A
  vault that only recovers a loss does not charge it.

The mark is per vault and not per depositor. Somebody who joins after a loss pays no performance fee until the old high
is reached again. When the vault is empty the mark is set to the current price.

## Getting money out

`withdraw` and `redeem` pay from idle first and then from the strategies, in list order. They can pay out what is liquid
minus what the queue is waiting for.

If that is not enough, a user calls `requestRedeem` on the queue, which takes their shares into escrow. The shares stay
invested and keep earning or losing until a keeper calls `process`. The keeper fills requests in order, at the share
price of that moment. A request that cannot be filled completely is filled as far as possible and stays at the front.
Filled assets wait in the queue contract until the owner claims them, also while the vault is paused. The part that has
not been filled can be cancelled at any time, which returns the shares.

## Upgrades

`VaultStorage.sol` has one contract per version. Variables are only ever appended. The OpenZeppelin base contracts keep
their state in ERC-7201 namespaces and do not take part in this layout. `test/upgrade.test.ts` checks the layout against
V1.

What V2 changed:

|                 | V1                                    | V2                                |
| --------------- | ------------------------------------- | --------------------------------- |
| Losses          | visible after a report                | visible at once                   |
| Performance fee | on each reported gain, at report time | on the share price above the mark |
| Management fee  | none                                  | yes                               |
| Illiquid exits  | revert                                | withdrawal queue                  |
| Errors          | revert strings                        | custom errors                     |
