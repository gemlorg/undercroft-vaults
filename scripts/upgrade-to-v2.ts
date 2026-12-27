/**
 * Upgrades a V1 vault to V2 in one transaction together with initializeV2.
 *
 * With VAULT_ADDRESS set, upgrades that proxy. Without it, on the hardhat network, it deploys a V1 vault first
 * and upgrades that one, which is what CI runs.
 */
import { ethers, network, upgrades } from "hardhat";

import { isLocal, loadConfig } from "./lib/config";
import { deployQueue } from "./lib/deployVault";

async function deployV1ForDryRun(): Promise<string> {
  const [deployer] = await ethers.getSigners();
  const asset = await ethers.deployContract("MockERC20", ["USD Coin (mock)", "USDC", 6]);
  const vault = await upgrades.deployProxy(
    await ethers.getContractFactory("UndercroftVaultV1"),
    [await asset.getAddress(), "Undercroft USDC Vault", "ucUSDC", deployer.address, deployer.address, 1000, 10n ** 13n],
    { kind: "uups" },
  );
  await vault.waitForDeployment();
  return vault.getAddress();
}

async function main() {
  const config = loadConfig(network.name);
  const [signer] = await ethers.getSigners();

  let address = process.env.VAULT_ADDRESS;
  if (!address) {
    if (!isLocal(network.name)) throw new Error("VAULT_ADDRESS is not set");
    address = await deployV1ForDryRun();
  }

  const v1 = await ethers.getContractAt("UndercroftVaultV1", address);
  if (!(await v1.hasRole(await v1.UPGRADER_ROLE(), signer.address))) {
    await (await v1.grantRole(await v1.UPGRADER_ROLE(), signer.address)).wait();
  }

  const queue = await deployQueue(address, ethers.parseUnits(config.minRequestShares, await v1.decimals()));
  const vault = await upgrades.upgradeProxy(address, await ethers.getContractFactory("UndercroftVault"), {
    call: { fn: "initializeV2", args: [await queue.getAddress(), config.managementFeeBps] },
  });
  await vault.waitForDeployment();

  console.log(`vault            ${address}`);
  console.log(`implementation   ${await upgrades.erc1967.getImplementationAddress(address)}`);
  console.log(`queue            ${await queue.getAddress()}`);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
