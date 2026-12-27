import { time } from "@nomicfoundation/hardhat-network-helpers";
import { ethers, upgrades } from "hardhat";

import { deployVault } from "../../scripts/lib/deployVault";
import type { UndercroftVaultV1 } from "../../typechain-types";

export const DAY = 24 * 60 * 60;
export const YEAR = 365 * DAY;

export const usdc = (amount: number | string) => ethers.parseUnits(String(amount), 6);
/** Whole shares. The vault has three more decimals than the asset. */
export const shares = (amount: number | string) => ethers.parseUnits(String(amount), 9);

export async function deployTokens() {
  const [admin, strategist, keeper, guardian, feeRecipient, alice, bob, carol] = await ethers.getSigners();
  const asset = await ethers.deployContract("MockERC20", ["USD Coin", "USDC", 6]);
  for (const user of [alice, bob, carol]) await asset.mint(user, usdc(1_000_000));
  return { admin, strategist, keeper, guardian, feeRecipient, alice, bob, carol, asset };
}

/** A V2 vault without strategies. Fees are off unless a test turns them on. */
export async function vaultFixture() {
  const base = await deployTokens();
  const { admin, strategist, keeper, guardian, feeRecipient, asset } = base;

  const { vault, queue } = await deployVault({
    asset: await asset.getAddress(),
    name: "Undercroft USDC Vault",
    symbol: "ucUSDC",
    admin: admin.address,
    feeRecipient: feeRecipient.address,
    performanceFeeBps: 0,
    managementFeeBps: 0,
    depositCap: ethers.MaxUint256,
    minRequestShares: shares(1),
  });
  await vault.grantRole(await vault.STRATEGIST_ROLE(), strategist);
  await vault.grantRole(await vault.KEEPER_ROLE(), keeper);
  await vault.grantRole(await vault.GUARDIAN_ROLE(), guardian);
  for (const user of [base.alice, base.bob, base.carol]) {
    await asset.connect(user).approve(vault, ethers.MaxUint256);
    await vault.connect(user).approve(queue, ethers.MaxUint256);
  }
  return { ...base, vault, queue };
}

export async function deployMarketStrategy(vault: string, asset: string) {
  const reward = await ethers.deployContract("MockERC20", ["Market Reward", "RWD", 18]);
  const market = await ethers.deployContract("MockMoneyMarket", [asset, await reward.getAddress()]);
  // 1 RWD = 2 USDC
  const router = await ethers.deployContract("MockSwapRouter", [usdc(2)]);
  const strategy = await ethers.deployContract("MoneyMarketStrategy", [
    vault,
    await market.getAddress(),
    await reward.getAddress(),
    await router.getAddress(),
  ]);
  return { reward, market, router, strategy };
}

/** The V2 vault with a money market strategy first in line and an ERC-4626 strategy second. */
export async function strategiesFixture() {
  const base = await vaultFixture();
  const { vault, asset } = base;

  const {
    reward,
    market,
    router,
    strategy: lending,
  } = await deployMarketStrategy(await vault.getAddress(), await asset.getAddress());
  const target = await ethers.deployContract("MockTargetVault", [await asset.getAddress()]);
  const nested = await ethers.deployContract("ERC4626Strategy", [await vault.getAddress(), await target.getAddress()]);

  await vault.addStrategy(lending, usdc(1_000_000));
  await vault.addStrategy(nested, usdc(1_000_000));
  return { ...base, reward, market, router, lending, target, nested };
}

export async function vaultV1Fixture() {
  const base = await deployTokens();
  const { admin, strategist, keeper, feeRecipient, asset } = base;

  const v1 = (await upgrades.deployProxy(
    await ethers.getContractFactory("UndercroftVaultV1"),
    [
      await asset.getAddress(),
      "Undercroft USDC Vault",
      "ucUSDC",
      admin.address,
      feeRecipient.address,
      1000,
      ethers.MaxUint256,
    ],
    { kind: "uups" },
  )) as unknown as UndercroftVaultV1;
  await v1.grantRole(await v1.STRATEGIST_ROLE(), strategist);
  await v1.grantRole(await v1.KEEPER_ROLE(), keeper);
  await v1.grantRole(await v1.UPGRADER_ROLE(), admin);

  const { market, strategy: lending } = await deployMarketStrategy(await v1.getAddress(), await asset.getAddress());
  await v1.addStrategy(lending, usdc(1_000_000));
  for (const user of [base.alice, base.bob]) await asset.connect(user).approve(v1, ethers.MaxUint256);
  return { ...base, v1, market, lending };
}

export const passDays = (days: number) => time.increase(Math.round(days * DAY));
