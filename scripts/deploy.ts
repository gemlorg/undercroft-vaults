import { ethers, network } from "hardhat";

import { isLocal, loadConfig } from "./lib/config";
import { deployVault } from "./lib/deployVault";

// _decimalsOffset() in the vault
const SHARE_DECIMALS_OFFSET = 3n;

async function main() {
  const config = loadConfig(network.name);
  const [deployer] = await ethers.getSigners();

  let asset = config.asset;
  if (!asset) {
    if (!isLocal(network.name)) throw new Error(`config/vault.${network.name}.json has to set "asset"`);
    asset = await (await ethers.deployContract("MockERC20", ["USD Coin (mock)", "USDC", 6])).getAddress();
  }
  const decimals = await (await ethers.getContractAt("MockERC20", asset)).decimals();

  const { vault, queue } = await deployVault({
    asset,
    name: config.name,
    symbol: config.symbol,
    admin: deployer.address,
    feeRecipient: config.feeRecipient ?? deployer.address,
    performanceFeeBps: config.performanceFeeBps,
    managementFeeBps: config.managementFeeBps,
    depositCap: ethers.parseUnits(config.depositCap, decimals),
    minRequestShares: ethers.parseUnits(config.minRequestShares, decimals + SHARE_DECIMALS_OFFSET),
  });
  const lens = await ethers.deployContract("VaultLens");
  await lens.waitForDeployment();

  if (config.admin && config.admin !== deployer.address) {
    await (await vault.grantRole(await vault.DEFAULT_ADMIN_ROLE(), config.admin)).wait();
    await (await vault.renounceRole(await vault.DEFAULT_ADMIN_ROLE(), deployer.address)).wait();
  }

  console.log(`network  ${network.name}`);
  console.log(`asset    ${asset}`);
  console.log(`vault    ${await vault.getAddress()}`);
  console.log(`queue    ${await queue.getAddress()}`);
  console.log(`lens     ${await lens.getAddress()}`);
  console.log("Roles other than admin are not granted here, see docs/operations.md.");
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
