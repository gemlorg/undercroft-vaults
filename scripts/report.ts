/** Keeper job: report every strategy, then work through the withdrawal queue. */
import { ethers } from "hardhat";

const MAX_REQUESTS = 25n;

async function main() {
  const address = process.env.VAULT_ADDRESS;
  if (!address) throw new Error("VAULT_ADDRESS is not set");

  const vault = await ethers.getContractAt("UndercroftVault", address);
  for (const strategy of await vault.strategies()) {
    const [gain, loss] = await vault.report.staticCall(strategy);
    const tx = await vault.report(strategy);
    await tx.wait();
    console.log(`${strategy}  gain ${gain}  loss ${loss}  ${tx.hash}`);
  }

  const queue = await ethers.getContractAt("WithdrawalQueue", await vault.withdrawalQueue());
  if ((await queue.pendingShares()) > 0n) {
    const tx = await queue.process(MAX_REQUESTS);
    await tx.wait();
    console.log(`queue processed, ${await queue.pendingShares()} shares still pending  ${tx.hash}`);
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
