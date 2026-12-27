import { loadFixture } from "@nomicfoundation/hardhat-network-helpers";
import { expect } from "chai";

import { passDays, shares, strategiesFixture, usdc } from "./helpers/fixtures";

describe("WithdrawalQueue", () => {
  /** Alice and Bob have 1000 each, everything is lent out and the market has no cash left. */
  async function illiquid() {
    const f = await strategiesFixture();
    await f.vault.connect(f.alice).deposit(usdc(1000), f.alice);
    await f.vault.connect(f.bob).deposit(usdc(1000), f.bob);
    await f.vault.connect(f.strategist).allocate(f.lending, usdc(2000));
    await f.market.connect(f.carol).borrow(usdc(2000));
    await f.asset.connect(f.carol).approve(f.market, usdc(2000));
    return f;
  }

  it("escrows shares and lists the request", async () => {
    const { vault, queue, alice } = await loadFixture(illiquid);
    await expect(queue.connect(alice).requestRedeem(shares(400)))
      .to.emit(queue, "RedeemRequested")
      .withArgs(1, alice, shares(400));

    expect(await vault.balanceOf(queue)).to.equal(shares(400));
    expect(await queue.pendingShares()).to.equal(shares(400));
    expect(await queue.openRequestsOf(alice)).to.deep.equal([1n]);
    expect((await queue.getRequest(1)).owner).to.equal(alice.address);
  });

  it("turns down dust", async () => {
    const { queue, alice } = await loadFixture(illiquid);
    await expect(queue.connect(alice).requestRedeem(shares("0.5"))).to.be.revertedWithCustomError(
      queue,
      "RequestTooSmall",
    );
  });

  it("fills in order as liquidity comes back", async () => {
    const { market, queue, asset, keeper, alice, bob, carol } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(600));
    await queue.connect(bob).requestRedeem(shares(300));

    await queue.connect(keeper).process(10);
    expect(await queue.pendingShares()).to.equal(shares(900));

    await market.connect(carol).repay(usdc(700));
    await queue.connect(keeper).process(10);
    expect((await queue.getRequest(1)).claimable).to.equal(usdc(600));
    expect((await queue.getRequest(2)).claimable).to.equal(usdc(100));
    expect((await queue.getRequest(2)).shares).to.equal(shares(200));
    expect(await queue.head()).to.equal(2);

    await expect(queue.connect(alice).claim(1, alice)).to.changeTokenBalance(asset, alice, usdc(600));
    expect(await queue.openRequestsOf(alice)).to.deep.equal([]);
  });

  it("pays a partly filled request in instalments", async () => {
    const { market, queue, asset, keeper, alice, carol } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(600));

    await market.connect(carol).repay(usdc(250));
    await queue.connect(keeper).process(10);
    await expect(queue.connect(alice).claim(1, alice)).to.changeTokenBalance(asset, alice, usdc(250));
    await expect(queue.connect(alice).claim(1, alice)).to.be.revertedWithCustomError(queue, "NothingToClaim");
    expect(await queue.openRequestsOf(alice)).to.deep.equal([1n]);

    await market.connect(carol).repay(usdc(1000));
    await queue.connect(keeper).process(10);
    await expect(queue.connect(alice).claim(1, alice)).to.changeTokenBalance(asset, alice, usdc(350));
    expect(await queue.openRequestsOf(alice)).to.deep.equal([]);
    expect(await queue.totalClaimable()).to.equal(0);
  });

  it("returns the shares of a cancelled request and skips it", async () => {
    const { vault, market, queue, keeper, alice, bob, carol } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(600));
    await queue.connect(bob).requestRedeem(shares(300));

    await expect(queue.connect(alice).cancel(1)).to.changeTokenBalance(vault, alice, shares(600));
    expect(await queue.pendingShares()).to.equal(shares(300));

    await market.connect(carol).repay(usdc(300));
    await queue.connect(keeper).process(10);
    expect((await queue.getRequest(2)).claimable).to.equal(usdc(300));
    expect(await queue.length()).to.equal(0);
  });

  it("looks at no more requests than asked", async () => {
    const { market, queue, keeper, alice, carol } = await loadFixture(illiquid);
    for (let i = 0; i < 3; i++) await queue.connect(alice).requestRedeem(shares(10));
    await market.connect(carol).repay(usdc(1000));
    await queue.connect(keeper).process(2);
    expect(await queue.head()).to.equal(3);
    expect(await queue.pendingShares()).to.equal(shares(10));
  });

  it("only lets the owner claim or cancel", async () => {
    const { queue, alice, bob } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(600));
    await expect(queue.connect(bob).cancel(1)).to.be.revertedWithCustomError(queue, "NotRequestOwner");
    await expect(queue.connect(bob).claim(1, bob)).to.be.revertedWithCustomError(queue, "NotRequestOwner");
    await expect(queue.connect(bob).process(1)).to.be.revertedWithCustomError(queue, "MissingVaultRole");
  });

  it("keeps liquidity for the queue ahead of instant withdrawals and allocations", async () => {
    const { vault, market, queue, lending, nested, strategist, alice, bob, carol } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(600));
    await market.connect(carol).repay(usdc(1000));

    expect(await vault.maxWithdraw(bob)).to.be.closeTo(usdc(400), 1);
    await vault.connect(strategist).deallocate(lending, usdc(1000));
    await expect(vault.connect(strategist).allocate(nested, usdc(500))).to.be.revertedWithCustomError(
      vault,
      "InsufficientIdle",
    );
    await vault.connect(strategist).allocate(nested, usdc(399));
  });

  it("pays queued shares at the price of the day they are filled", async () => {
    const { market, queue, lending, keeper, vault, alice, carol } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(1000));
    await market.addInterest(lending, usdc(200));
    await vault.connect(keeper).report(lending);
    await passDays(3);

    await market.connect(carol).repay(usdc(2000));
    await queue.connect(keeper).process(1);
    expect((await queue.getRequest(1)).claimable).to.be.closeTo(usdc(1100), 1);
  });

  it("still pays claims while the vault is paused", async () => {
    const { vault, market, queue, asset, guardian, keeper, alice, carol } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(100));
    await market.connect(carol).repay(usdc(100));
    await queue.connect(keeper).process(1);
    await vault.connect(guardian).pause();
    await expect(queue.connect(alice).claim(1, alice)).to.changeTokenBalance(asset, alice, usdc(100));
  });

  it("rescues stray tokens but not users' funds", async () => {
    const { vault, market, queue, asset, admin, keeper, alice, bob, carol } = await loadFixture(illiquid);
    await queue.connect(alice).requestRedeem(shares(100));
    await market.connect(carol).repay(usdc(50));
    await queue.connect(keeper).process(1);
    await asset.connect(bob).transfer(queue, usdc(7));

    await expect(queue.connect(admin).rescueToken(asset, bob)).to.changeTokenBalance(asset, bob, usdc(7));
    await expect(queue.connect(admin).rescueToken(vault, bob)).to.changeTokenBalance(vault, bob, 0);
    await expect(queue.connect(bob).rescueToken(asset, bob)).to.be.revertedWithCustomError(queue, "MissingVaultRole");
  });
});
