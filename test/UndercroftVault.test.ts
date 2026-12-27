import { anyValue } from "@nomicfoundation/hardhat-chai-matchers/withArgs";
import { loadFixture, time } from "@nomicfoundation/hardhat-network-helpers";
import { expect } from "chai";
import { ethers } from "hardhat";

import { DAY, YEAR, passDays, shares, strategiesFixture, usdc, vaultFixture } from "./helpers/fixtures";

describe("UndercroftVault", () => {
  describe("deposits and withdrawals", () => {
    it("mints shares one to one while nothing has been earned", async () => {
      const { vault, alice, bob } = await loadFixture(vaultFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.connect(bob).mint(shares(500), bob);

      expect(await vault.decimals()).to.equal(9);
      expect(await vault.balanceOf(alice)).to.equal(shares(1000));
      expect(await vault.totalAssets()).to.equal(usdc(1500));
    });

    it("gives back what was put in", async () => {
      const { vault, asset, alice } = await loadFixture(vaultFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await expect(vault.connect(alice).redeem(shares(1000), alice, alice)).to.changeTokenBalance(
        asset,
        alice,
        usdc(1000),
      );
      expect(await vault.totalSupply()).to.equal(0);
    });

    it("lets an approved spender withdraw for the owner, and nobody else", async () => {
      const { vault, asset, alice, bob, carol } = await loadFixture(vaultFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.connect(alice).approve(bob, shares(400));

      await vault.connect(bob).withdraw(usdc(400), bob, alice);
      expect(await asset.balanceOf(bob)).to.equal(usdc(1_000_400));
      await expect(vault.connect(carol).withdraw(1, carol, alice)).to.be.revertedWithCustomError(
        vault,
        "ERC20InsufficientAllowance",
      );
    });

    it("enforces the deposit cap", async () => {
      const { vault, alice } = await loadFixture(vaultFixture);
      await vault.setDepositCap(usdc(1500));
      await vault.connect(alice).deposit(usdc(1000), alice);

      expect(await vault.maxDeposit(alice)).to.equal(usdc(500));
      await expect(vault.connect(alice).deposit(usdc(501), alice)).to.be.revertedWithCustomError(
        vault,
        "ERC4626ExceededMaxDeposit",
      );
      await vault.connect(alice).mint(await vault.maxMint(alice), alice);
      expect(await vault.maxDeposit(alice)).to.equal(0);
    });

    it("makes a share price attack on the first depositor expensive", async () => {
      const { vault, asset, alice, bob } = await loadFixture(vaultFixture);
      await vault.connect(alice).deposit(1, alice);
      await asset.connect(alice).transfer(vault, usdc(10_000));
      await vault.connect(bob).deposit(usdc(5_000), bob);

      const bobAssets = await vault.convertToAssets(await vault.balanceOf(bob));
      expect(bobAssets).to.be.greaterThan(usdc(4_990));
    });

    it("pulls from strategies in order when idle is not enough", async () => {
      const { vault, lending, nested, strategist, alice } = await loadFixture(strategiesFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.connect(strategist).allocate(lending, usdc(500));
      await vault.connect(strategist).allocate(nested, usdc(400));

      await vault.connect(alice).withdraw(usdc(700), alice, alice);
      expect((await vault.strategyParams(lending)).debt).to.equal(0);
      expect((await vault.strategyParams(nested)).debt).to.equal(usdc(300));
      expect(await vault.totalDebt()).to.equal(usdc(300));
      expect(await vault.totalIdle()).to.equal(0);
    });

    it("caps maxWithdraw and maxRedeem at what is liquid", async () => {
      const { vault, lending, market, strategist, alice } = await loadFixture(strategiesFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.connect(strategist).allocate(lending, usdc(900));
      await market.borrow(usdc(700));

      expect(await vault.maxWithdraw(alice)).to.equal(usdc(300));
      expect(await vault.maxRedeem(alice)).to.be.closeTo(shares(300), 1000);
      await expect(vault.connect(alice).withdraw(usdc(301), alice, alice)).to.be.revertedWithCustomError(
        vault,
        "ERC4626ExceededMaxWithdraw",
      );
      await vault.connect(alice).redeem(await vault.maxRedeem(alice), alice, alice);
      expect(await vault.availableLiquidity()).to.be.lessThanOrEqual(1);
    });
  });

  describe("strategies", () => {
    it("rejects strategies made for another vault and duplicates", async () => {
      const { vault, lending } = await loadFixture(strategiesFixture);
      await expect(vault.addStrategy(lending, 1)).to.be.revertedWithCustomError(vault, "StrategyAlreadyAdded");

      const other = await vaultFixture();
      const target = await ethers.deployContract("MockTargetVault", [await other.asset.getAddress()]);
      const foreign = await ethers.deployContract("ERC4626Strategy", [
        await other.vault.getAddress(),
        await target.getAddress(),
      ]);
      await expect(vault.addStrategy(foreign, 1)).to.be.revertedWithCustomError(vault, "StrategyMismatch");
    });

    it("respects idle and the debt limit when allocating", async () => {
      const { vault, lending, strategist, alice } = await loadFixture(strategiesFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.setDebtLimit(lending, usdc(600));

      await expect(vault.connect(strategist).allocate(lending, usdc(1001)))
        .to.be.revertedWithCustomError(vault, "InsufficientIdle")
        .withArgs(usdc(1000), usdc(1001));
      await expect(vault.connect(strategist).allocate(lending, usdc(601)))
        .to.be.revertedWithCustomError(vault, "DebtLimitExceeded")
        .withArgs(lending, usdc(601), usdc(600));
      await vault.connect(strategist).allocate(lending, usdc(600));
      expect(await lending.totalAssets()).to.equal(usdc(600));
    });

    it("changes the withdrawal order", async () => {
      const { vault, lending, nested, strategist } = await loadFixture(strategiesFixture);
      const [a, b] = [await lending.getAddress(), await nested.getAddress()];
      await vault.connect(strategist).setStrategyOrder([b, a]);
      expect(await vault.strategies()).to.deep.equal([b, a]);

      for (const bad of [[a], [a, a], [a, ethers.ZeroAddress]]) {
        await expect(vault.connect(strategist).setStrategyOrder(bad)).to.be.revertedWithCustomError(
          vault,
          "InvalidStrategyOrder",
        );
      }
    });

    it("retires a strategy and keeps its last gain", async () => {
      const { vault, lending, nested, market, strategist, alice } = await loadFixture(strategiesFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.connect(strategist).allocate(lending, usdc(1000));
      await market.addInterest(lending, usdc(50));

      await vault.retireStrategy(lending);
      expect(await vault.strategies()).to.deep.equal([await nested.getAddress()]);
      expect(await vault.totalIdle()).to.equal(usdc(1050));
      expect(await vault.totalAssets()).to.equal(usdc(1000));
      await passDays(3);
      expect(await vault.totalAssets()).to.equal(usdc(1050));
    });

    it("retires an illiquid strategy in two goes", async () => {
      const { vault, lending, market, asset, strategist, alice } = await loadFixture(strategiesFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.connect(strategist).allocate(lending, usdc(1000));
      await market.connect(alice).borrow(usdc(600));

      await vault.retireStrategy(lending);
      expect((await vault.strategyParams(lending)).debt).to.equal(usdc(600));
      await expect(vault.connect(strategist).allocate(lending, 1)).to.be.revertedWithCustomError(
        vault,
        "StrategyNotActive",
      );

      await asset.connect(alice).approve(market, usdc(600));
      await market.connect(alice).repay(usdc(600));
      await vault.retireStrategy(lending);
      expect(await vault.strategies()).to.have.length(1);
      expect(await vault.totalDebt()).to.equal(0);
    });

    it("writes a strategy off and can take it back", async () => {
      const { vault, lending, strategist, keeper, alice } = await loadFixture(strategiesFixture);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.connect(strategist).allocate(lending, usdc(400));

      await expect(vault.writeOffStrategy(lending)).to.emit(vault, "StrategyWrittenOff").withArgs(lending, usdc(400));
      expect(await vault.totalAssets()).to.equal(usdc(600));

      await vault.addStrategy(lending, usdc(400));
      await vault.connect(keeper).report(lending);
      await passDays(3);
      expect(await vault.totalAssets()).to.equal(usdc(1000));
    });
  });

  describe("reports", () => {
    async function invested() {
      const f = await strategiesFixture();
      await f.vault.connect(f.alice).deposit(usdc(1000), f.alice);
      await f.vault.connect(f.strategist).allocate(f.lending, usdc(500));
      await f.vault.connect(f.strategist).allocate(f.nested, usdc(500));
      return f;
    }

    it("releases a gain over the unlock period", async () => {
      const { vault, lending, market, keeper } = await loadFixture(invested);
      await market.addInterest(lending, usdc(90));
      expect(await vault.totalAssets()).to.equal(usdc(1000));

      await expect(vault.connect(keeper).report(lending))
        .to.emit(vault, "StrategyReported")
        .withArgs(lending, usdc(90), 0, usdc(590));
      expect(await vault.totalAssets()).to.equal(usdc(1000));

      await passDays(1);
      expect(await vault.totalAssets()).to.equal(usdc(1030));
      await passDays(2);
      expect(await vault.totalAssets()).to.equal(usdc(1090));
    });

    it("adds a new gain to what is still locked", async () => {
      const { vault, lending, market, keeper } = await loadFixture(invested);
      await market.addInterest(lending, usdc(90));
      await vault.connect(keeper).report(lending);
      await passDays(1);
      await market.addInterest(lending, usdc(30));
      await vault.connect(keeper).report(lending);
      expect(await vault.lockedProfitNow()).to.be.closeTo(usdc(90), usdc("0.01"));
    });

    it("shows a loss before it is reported", async () => {
      const { vault, lending, market, keeper } = await loadFixture(invested);
      await market.addBadDebt(lending, usdc(100));
      expect(await vault.unrealisedLoss()).to.equal(usdc(100));
      expect(await vault.totalAssets()).to.equal(usdc(900));

      await vault.connect(keeper).report(lending);
      expect(await vault.unrealisedLoss()).to.equal(0);
      expect(await vault.totalAssets()).to.equal(usdc(900));
    });

    it("lets locked profit absorb a loss", async () => {
      const { vault, lending, nested, market, asset, target, keeper } = await loadFixture(invested);
      await market.addInterest(lending, usdc(90));
      await vault.connect(keeper).report(lending);
      await asset.burn(target, usdc(40));

      expect(await vault.totalAssets()).to.be.closeTo(usdc(1000), usdc("0.01"));
      await vault.connect(keeper).report(nested);
      expect(await vault.totalAssets()).to.be.closeTo(usdc(1000), usdc("0.01"));
      expect(await vault.lockedProfitNow()).to.be.closeTo(usdc(50), usdc("0.01"));
    });

    it("does not move the price when a gain is reported next to a pending loss", async () => {
      const { vault, lending, market, asset, target, keeper } = await loadFixture(invested);
      await asset.burn(target, usdc(40));
      await market.addInterest(lending, usdc(90));

      const before = await vault.totalAssets();
      await vault.connect(keeper).report(lending);
      expect(await vault.totalAssets()).to.equal(before);
      expect(await vault.unrealisedLoss()).to.equal(0);
      expect(await vault.lockedProfitNow()).to.equal(usdc(90));
    });

    it("uses a new unlock period for the next report", async () => {
      const { vault, lending, market, keeper } = await loadFixture(invested);
      await vault.setProfitUnlockPeriod(10 * DAY);
      await market.addInterest(lending, usdc(100));
      await vault.connect(keeper).report(lending);
      await passDays(5);
      expect(await vault.totalAssets()).to.equal(usdc(1050));

      for (const period of [60, 31 * DAY]) {
        await expect(vault.setProfitUnlockPeriod(period)).to.be.revertedWithCustomError(
          vault,
          "UnlockPeriodOutOfRange",
        );
      }
    });
  });

  describe("fees", () => {
    async function withFees() {
      const f = await strategiesFixture();
      await f.vault.setFees(1000, 0);
      await f.vault.connect(f.alice).deposit(usdc(1000), f.alice);
      await f.vault.connect(f.strategist).allocate(f.lending, usdc(1000));
      return f;
    }

    it("mints the management fee over time", async () => {
      const { vault, feeRecipient, alice } = await loadFixture(vaultFixture);
      await vault.setFees(0, 200);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await time.increase(YEAR);

      const quoted = await vault.convertToAssets(await vault.balanceOf(alice));
      expect(quoted).to.be.closeTo(usdc(980), usdc("0.01"));
      await vault.accrueFees();
      expect(await vault.convertToAssets(await vault.balanceOf(alice))).to.be.closeTo(quoted, 10);
      expect(await vault.convertToAssets(await vault.balanceOf(feeRecipient))).to.be.closeTo(usdc(20), usdc("0.01"));
    });

    it("takes the performance fee as profit unlocks", async () => {
      const { vault, lending, market, keeper, feeRecipient } = await loadFixture(withFees);
      await market.addInterest(lending, usdc(100));
      await vault.connect(keeper).report(lending);
      expect(await vault.balanceOf(feeRecipient)).to.equal(0);

      await passDays(3);
      await vault.accrueFees();
      expect(await vault.convertToAssets(await vault.balanceOf(feeRecipient))).to.be.closeTo(usdc(10), 5);
    });

    it("does not charge for recovering a loss", async () => {
      const { vault, lending, market, keeper, feeRecipient } = await loadFixture(withFees);
      await market.addBadDebt(lending, usdc(100));
      await vault.connect(keeper).report(lending);
      await market.addInterest(lending, usdc(100));
      await vault.connect(keeper).report(lending);
      await passDays(3);
      await vault.accrueFees();
      expect(await vault.balanceOf(feeRecipient)).to.equal(0);

      await market.addInterest(lending, usdc(50));
      await vault.connect(keeper).report(lending);
      await passDays(3);
      await vault.accrueFees();
      expect(await vault.convertToAssets(await vault.balanceOf(feeRecipient))).to.be.closeTo(usdc(5), 5);
    });

    it("does not charge a new depositor for the time the vault was empty", async () => {
      const { vault, feeRecipient, alice } = await loadFixture(vaultFixture);
      await vault.setFees(1000, 200);
      await time.increase(YEAR);
      await vault.connect(alice).deposit(usdc(1000), alice);
      await vault.accrueFees();
      expect(await vault.convertToAssets(await vault.balanceOf(feeRecipient))).to.be.lessThan(usdc("0.001"));
    });

    it("settles at the old rate when fees change", async () => {
      const { vault, lending, market, keeper, feeRecipient } = await loadFixture(withFees);
      await market.addInterest(lending, usdc(100));
      await vault.connect(keeper).report(lending);
      await passDays(3);
      await vault.setFees(3000, 0);
      await vault.accrueFees();
      expect(await vault.convertToAssets(await vault.balanceOf(feeRecipient))).to.be.closeTo(usdc(10), 5);
    });

    it("quotes previews with pending fees included", async () => {
      const { vault, lending, market, keeper, alice } = await loadFixture(withFees);
      await market.addInterest(lending, usdc(100));
      await vault.connect(keeper).report(lending);
      await passDays(5);

      const quote = await vault.previewRedeem(shares(300));
      await expect(vault.connect(alice).redeem(shares(300), alice, alice))
        .to.emit(vault, "Withdraw")
        .withArgs(alice, alice, alice, (assets: bigint) => assets >= quote - 1n && assets <= quote + 1n, shares(300));
    });

    it("bounds the fees", async () => {
      const { vault } = await loadFixture(vaultFixture);
      await expect(vault.setFees(3001, 0)).to.be.revertedWithCustomError(vault, "FeeTooHigh").withArgs(3001, 3000);
      await expect(vault.setFees(0, 501)).to.be.revertedWithCustomError(vault, "FeeTooHigh").withArgs(501, 500);
    });
  });

  describe("access control", () => {
    it("closes deposits and withdrawals while paused", async () => {
      const { vault, guardian, alice } = await loadFixture(vaultFixture);
      await vault.connect(alice).deposit(usdc(10), alice);
      await vault.connect(guardian).pause();

      expect(await vault.maxDeposit(alice)).to.equal(0);
      expect(await vault.maxRedeem(alice)).to.equal(0);
      await expect(vault.connect(alice).deposit(1, alice)).to.be.revertedWithCustomError(vault, "EnforcedPause");
      await expect(vault.connect(alice).redeem(1, alice, alice)).to.be.revertedWithCustomError(vault, "EnforcedPause");

      await expect(vault.connect(guardian).unpause()).to.be.revertedWithCustomError(
        vault,
        "AccessControlUnauthorizedAccount",
      );
      await vault.unpause();
      await vault.connect(alice).redeem(shares(10), alice, alice);
    });

    it("keeps outsiders away from privileged calls", async () => {
      const { vault, lending, nested, alice } = await loadFixture(strategiesFixture);
      const outsider = vault.connect(alice);
      const calls = [
        () => outsider.addStrategy(lending, 1),
        () => outsider.setDebtLimit(lending, 1),
        () => outsider.setStrategyOrder([nested, lending]),
        () => outsider.allocate(lending, 1),
        () => outsider.deallocate(lending, 1),
        () => outsider.report(lending),
        () => outsider.retireStrategy(lending),
        () => outsider.writeOffStrategy(lending),
        () => outsider.setFees(0, 0),
        () => outsider.setFeeRecipient(alice),
        () => outsider.setProfitUnlockPeriod(DAY),
        () => outsider.setDepositCap(0),
        () => outsider.pause(),
      ];
      for (const call of calls) {
        await expect(call())
          .to.be.revertedWithCustomError(vault, "AccessControlUnauthorizedAccount")
          .withArgs(alice, anyValue);
      }
      await expect(lending.connect(alice).withdraw(1)).to.be.revertedWithCustomError(lending, "OnlyVault");
    });

    it("cannot be initialised twice", async () => {
      const { vault, queue, asset, admin } = await loadFixture(vaultFixture);
      await expect(vault.initialize(asset, "", "", admin, admin, 0, 0)).to.be.revertedWithCustomError(
        vault,
        "InvalidInitialization",
      );
      await expect(vault.initializeV2(queue, 0)).to.be.revertedWithCustomError(vault, "InvalidInitialization");
    });
  });
});
