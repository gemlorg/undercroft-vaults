import { loadFixture } from "@nomicfoundation/hardhat-network-helpers";
import { expect } from "chai";
import { ethers, upgrades } from "hardhat";

import { deployQueue } from "../scripts/lib/deployVault";
import type { UndercroftVault, UndercroftVaultV1 } from "../typechain-types";
import { DAY, passDays, shares, usdc, vaultV1Fixture } from "./helpers/fixtures";

describe("upgrade from V1", () => {
  async function upgrade(v1: UndercroftVaultV1, managementFeeBps = 0) {
    const queue = await deployQueue(await v1.getAddress(), shares(1));
    const vault = (await upgrades.upgradeProxy(v1, await ethers.getContractFactory("UndercroftVault"), {
      call: { fn: "initializeV2", args: [await queue.getAddress(), managementFeeBps] },
    })) as unknown as UndercroftVault;
    return { vault, queue };
  }

  it("has a compatible storage layout", async () => {
    await upgrades.validateUpgrade(
      await ethers.getContractFactory("UndercroftVaultV1"),
      await ethers.getContractFactory("UndercroftVault"),
      { kind: "uups" },
    );
  });

  it("keeps balances, debt, roles and settings", async () => {
    const { v1, lending, strategist, feeRecipient, alice, bob } = await loadFixture(vaultV1Fixture);
    await v1.connect(alice).deposit(usdc(1000), alice);
    await v1.connect(bob).deposit(usdc(500), bob);
    await v1.connect(strategist).allocate(lending, usdc(1200));

    const { vault, queue } = await upgrade(v1);
    expect(await vault.getAddress()).to.equal(await v1.getAddress());
    expect(await vault.balanceOf(alice)).to.equal(shares(1000));
    expect(await vault.totalDebt()).to.equal(usdc(1200));
    expect((await vault.strategyParams(lending)).debt).to.equal(usdc(1200));
    expect(await vault.totalAssets()).to.equal(usdc(1500));
    expect(await vault.performanceFeeBps()).to.equal(1000);
    expect(await vault.profitUnlockPeriod()).to.equal(3 * DAY);
    expect(await vault.feeRecipient()).to.equal(feeRecipient.address);
    expect(await vault.withdrawalQueue()).to.equal(await queue.getAddress());
    expect(await vault.hasRole(await vault.STRATEGIST_ROLE(), strategist)).to.equal(true);

    await vault.connect(bob).redeem(shares(500), bob, bob);
    expect(await vault.totalAssets()).to.equal(usdc(1000));
  });

  it("does not charge the performance fee again on V1 gains", async () => {
    const { v1, lending, market, strategist, keeper, feeRecipient, alice } = await loadFixture(vaultV1Fixture);
    await v1.connect(alice).deposit(usdc(1000), alice);
    await v1.connect(strategist).allocate(lending, usdc(1000));
    await market.addInterest(lending, usdc(200));
    await v1.connect(keeper).report(lending);
    const feeShares = await v1.balanceOf(feeRecipient);
    expect(await v1.convertToAssets(feeShares)).to.be.closeTo(usdc(20), 1);
    await passDays(7);

    const { vault } = await upgrade(v1);
    await vault.accrueFees();
    expect(await vault.balanceOf(feeRecipient)).to.equal(feeShares);
  });

  it("charges V2 fees on what is earned afterwards", async () => {
    const { v1, lending, market, strategist, keeper, feeRecipient, alice } = await loadFixture(vaultV1Fixture);
    await v1.connect(alice).deposit(usdc(1000), alice);
    await v1.connect(strategist).allocate(lending, usdc(1000));

    const { vault } = await upgrade(v1);
    await market.addInterest(lending, usdc(100));
    await vault.connect(keeper).report(lending);
    await passDays(3);
    await vault.accrueFees();
    expect(await vault.convertToAssets(await vault.balanceOf(feeRecipient))).to.be.closeTo(usdc(10), 5);
  });

  it("only runs for an upgrader, with a queue that points back at the vault", async () => {
    const { v1, alice } = await loadFixture(vaultV1Fixture);
    const implementation = await ethers.deployContract("UndercroftVault");
    await expect(v1.connect(alice).upgradeToAndCall(implementation, "0x")).to.be.revertedWithCustomError(
      v1,
      "AccessControlUnauthorizedAccount",
    );

    const other = await vaultV1Fixture();
    const foreignQueue = await deployQueue(await other.v1.getAddress(), 1n);
    const call = implementation.interface.encodeFunctionData("initializeV2", [await foreignQueue.getAddress(), 0]);
    await expect(v1.upgradeToAndCall(implementation, call)).to.be.revertedWithCustomError(
      implementation,
      "QueueMismatch",
    );
  });
});
