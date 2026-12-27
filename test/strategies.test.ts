import { loadFixture } from "@nomicfoundation/hardhat-network-helpers";
import { expect } from "chai";
import { ethers } from "hardhat";

import { passDays, strategiesFixture, usdc } from "./helpers/fixtures";

describe("MoneyMarketStrategy", () => {
  async function lent() {
    const f = await strategiesFixture();
    await f.vault.connect(f.alice).deposit(usdc(1000), f.alice);
    await f.vault.connect(f.strategist).allocate(f.lending, usdc(1000));
    return f;
  }

  it("compounds rewards into the position", async () => {
    const { vault, market, lending, keeper } = await loadFixture(lent);
    await market.addRewards(lending, ethers.parseEther("5"));
    await lending.connect(keeper).compound(usdc(10));
    expect(await lending.totalAssets()).to.equal(usdc(1010));
    // only counts once reported and unlocked
    expect(await vault.totalAssets()).to.equal(usdc(1000));
    await vault.connect(keeper).report(lending);
    await passDays(3);
    expect(await vault.totalAssets()).to.equal(usdc(1010));
  });

  it("does nothing without rewards", async () => {
    const { lending, keeper } = await loadFixture(lent);
    await lending.connect(keeper).compound(0);
    expect(await lending.totalAssets()).to.equal(usdc(1000));
  });

  it("honours the slippage limit and the keeper role", async () => {
    const { market, router, lending, keeper, alice } = await loadFixture(lent);
    await market.addRewards(lending, ethers.parseEther("5"));
    await expect(lending.connect(keeper).compound(usdc(11))).to.be.revertedWithCustomError(router, "TooLittleReceived");
    await expect(lending.connect(alice).compound(0)).to.be.revertedWithCustomError(lending, "MissingVaultRole");
  });

  it("refuses to rescue the asset or the reward token", async () => {
    const { asset, reward, lending, admin } = await loadFixture(lent);
    for (const token of [asset, reward]) {
      await expect(lending.connect(admin).rescueToken(token, admin)).to.be.revertedWithCustomError(
        lending,
        "ProtectedToken",
      );
    }
    const stray = await ethers.deployContract("MockERC20", ["Stray", "STR", 18]);
    await stray.mint(lending, 5);
    await expect(lending.connect(admin).rescueToken(stray, admin)).to.changeTokenBalance(stray, admin, 5);
  });
});

describe("ERC4626Strategy", () => {
  async function nestedOnly() {
    const f = await strategiesFixture();
    await f.vault.connect(f.alice).deposit(usdc(1000), f.alice);
    await f.vault.connect(f.strategist).allocate(f.nested, usdc(800));
    return f;
  }

  it("follows the target's share price", async () => {
    const { asset, target, nested } = await loadFixture(nestedOnly);
    await asset.mint(target, usdc(80));
    expect(await nested.totalAssets()).to.be.closeTo(usdc(880), 1);
  });

  it("reports the target's withdrawal limit as its liquidity", async () => {
    const { vault, target, nested, strategist } = await loadFixture(nestedOnly);
    await target.setWithdrawLimit(usdc(100));
    expect(await nested.availableLiquidity()).to.equal(usdc(100));
    expect(await vault.availableLiquidity()).to.equal(usdc(300));

    await vault.connect(strategist).deallocate(nested, usdc(500));
    expect(await vault.totalIdle()).to.equal(usdc(300));
  });

  it("rejects a target on another asset", async () => {
    const { vault } = await loadFixture(nestedOnly);
    const other = await ethers.deployContract("MockERC20", ["Other", "OTH", 18]);
    const target = await ethers.deployContract("MockTargetVault", [await other.getAddress()]);
    const factory = await ethers.getContractFactory("ERC4626Strategy");
    await expect(factory.deploy(vault, target)).to.be.revertedWithCustomError(factory, "TargetAssetMismatch");
  });
});

describe("VaultLens", () => {
  it("collects the vault and a user's position", async () => {
    const { vault, queue, nested, lending, strategist, alice } = await loadFixture(strategiesFixture);
    const lens = await ethers.deployContract("VaultLens");
    await vault.connect(alice).deposit(usdc(1000), alice);
    await vault.connect(strategist).allocate(nested, usdc(250));
    await queue.connect(alice).requestRedeem(ethers.parseUnits("100", 9));

    const view = await lens.vaultView(vault);
    expect(view.totalAssets).to.equal(usdc(1000));
    expect(view.idle).to.equal(usdc(750));
    expect(view.strategies.map((s) => s.strategy)).to.deep.equal([
      await lending.getAddress(),
      await nested.getAddress(),
    ]);
    expect(view.strategies[1].debt).to.equal(usdc(250));

    const position = await lens.position(vault, alice);
    expect(position.queuedShares).to.equal(ethers.parseUnits("100", 9));
    expect(position.assets).to.equal(usdc(900));
    expect(position.openRequests).to.deep.equal([1n]);
  });
});
