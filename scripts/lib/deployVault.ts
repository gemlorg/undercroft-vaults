import { ethers, upgrades } from "hardhat";

import type { UndercroftVault, WithdrawalQueue } from "../../typechain-types";

export interface DeployParams {
  asset: string;
  name: string;
  symbol: string;
  admin: string;
  feeRecipient: string;
  performanceFeeBps: number;
  managementFeeBps: number;
  depositCap: bigint;
  minRequestShares: bigint;
}

/**
 * Deploys the vault proxy, then its queue, then closes the loop with initializeV2.
 * The signer has to be `params.admin`, since initializeV2 is admin only.
 */
export async function deployVault(params: DeployParams): Promise<{ vault: UndercroftVault; queue: WithdrawalQueue }> {
  const vault = (await upgrades.deployProxy(
    await ethers.getContractFactory("UndercroftVault"),
    [
      params.asset,
      params.name,
      params.symbol,
      params.admin,
      params.feeRecipient,
      params.performanceFeeBps,
      params.depositCap,
    ],
    { kind: "uups" },
  )) as unknown as UndercroftVault;
  await vault.waitForDeployment();

  const queue = await deployQueue(await vault.getAddress(), params.minRequestShares);
  await (await vault.initializeV2(await queue.getAddress(), params.managementFeeBps)).wait();
  return { vault, queue };
}

export async function deployQueue(vault: string, minRequestShares: bigint): Promise<WithdrawalQueue> {
  const queue = (await upgrades.deployProxy(
    await ethers.getContractFactory("WithdrawalQueue"),
    [vault, minRequestShares],
    { kind: "uups" },
  )) as unknown as WithdrawalQueue;
  await queue.waitForDeployment();
  return queue;
}
