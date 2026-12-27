# Undercroft Vaults

Undercroft is an ERC-4626 vault. People deposit one ERC-20 token, the vault spreads it over several strategies, and
the yield shows up in the share price. When too much of the money is lent out to pay somebody straight away, they can
join a withdrawal queue.

> **Unaudited. Not for production use.** Nobody outside the project has reviewed this code. It is not deployed on any
> public network. Do not put real funds in it.

## What is in here

| Path                                           | What it does                                                |
| ---------------------------------------------- | ----------------------------------------------------------- |
| `contracts/vault/UndercroftVault.sol`          | The vault (V2): accounting, fees, strategies, instant exits |
| `contracts/vault/VaultStorage.sol`             | Append-only storage layout of the vault proxy               |
| `contracts/queue/WithdrawalQueue.sol`          | First-in first-out redemptions for when the vault is short  |
| `contracts/strategies/MoneyMarketStrategy.sol` | Lends in a pooled money market, compounds the reward token  |
| `contracts/strategies/ERC4626Strategy.sol`     | Deposits into another ERC-4626 vault                        |
| `contracts/periphery/VaultLens.sol`            | Batched reads for a frontend                                |
| `contracts/legacy/UndercroftVaultV1.sol`       | Deprecated first version, kept for the upgrade tests        |

[docs/architecture.md](docs/architecture.md) explains how the pieces work together,
[docs/operations.md](docs/operations.md) is for whoever runs a vault.

## Getting started

Needs Node 22 (`.nvmrc`). Newer versions up to 26 install too, but Hardhat prints a warning on versions it does not
support yet. The first compile downloads solc 0.8.28.

```sh
npm ci
npm run compile
npm test
```

Other things worth knowing:

```sh
npm run lint          # solhint and prettier
npm run typecheck     # compiles first, the types are generated
npm run coverage
npm run test:gas
npm run deploy:dry    # deploys to an in-process chain with a mock token
npm run upgrade:dry   # deploys a V1 vault and upgrades it to V2
```

`npm run slither` needs [Slither](https://github.com/crytic/slither) on your path (`pip install slither-analyzer`).

### Local node

```sh
npx hardhat node                # terminal 1
npm run deploy:local            # terminal 2
```

### Other networks

Copy `.env.example` to `.env`, set `RPC_URL` and `DEPLOYER_KEY`, and add `config/vault.live.json` with at least `asset`,
`admin` and `feeRecipient`. Then:

```sh
npx hardhat run scripts/deploy.ts --network live
```

## License

MIT
