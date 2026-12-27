import { expect } from "chai";
import { ethers } from "hardhat";

import { YEAR } from "./helpers/fixtures";

const RAY = 10n ** 27n;

describe("FeeMath", () => {
  const deploy = () => ethers.deployContract("FeeMathHarness");

  it("prices an empty vault at one asset unit per virtual share", async () => {
    const math = await deploy();
    expect(await math.price(0, 0, 1000)).to.equal(RAY / 1000n);
  });

  it("charges the yearly management fee over a year and half of it over half a year", async () => {
    const math = await deploy();
    expect(await math.managementFee(1_000_000, 200, YEAR)).to.equal(20_000);
    expect(await math.managementFee(1_000_000, 200, YEAR / 2)).to.equal(10_000);
    expect(await math.managementFee(1_000_000, 200, 0)).to.equal(0);
  });

  it("charges performance only above the mark", async () => {
    const math = await deploy();
    expect(await math.performanceFee(RAY, RAY, 1_000_000, 1000)).to.equal(0);
    expect(await math.performanceFee(RAY / 2n, RAY, 1_000_000, 1000)).to.equal(0);
    expect(await math.performanceFee((RAY * 3n) / 2n, RAY, 1_000_000, 1000)).to.equal(50_000);
  });

  for (const [fee, assets, supply] of [
    [1n, 1_000n, 1_000_000n],
    [50_000n, 1_000_000n, 1_000_000_000n],
    [123_456n, 7_654_321n, 6_543_210_987n],
  ]) {
    it(`mints shares worth ${fee} out of ${assets}`, async () => {
      const math = await deploy();
      const minted = await math.toShares(fee, assets, supply, 1000);
      const worth = (minted * (assets + 1n)) / (supply + minted + 1000n);
      expect(worth).to.be.closeTo(fee, 1n);
    });
  }
});
