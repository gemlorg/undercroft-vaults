import fs from "node:fs";
import path from "node:path";

export interface VaultConfig {
  name: string;
  symbol: string;
  performanceFeeBps: number;
  managementFeeBps: number;
  /** Whole units of the asset. */
  depositCap: string;
  /** Whole shares. */
  minRequestShares: string;
  /** Needed on a live network. Left out locally, where a mock is deployed. */
  asset?: string;
  admin?: string;
  feeRecipient?: string;
}

/** Reads config/vault.json, with config/vault.<network>.json on top if there is one. */
export function loadConfig(network: string): VaultConfig {
  const dir = path.join(__dirname, "..", "..", "config");
  const read = (file: string) => JSON.parse(fs.readFileSync(path.join(dir, file), "utf8"));
  const override = `vault.${network}.json`;
  return {
    ...read("vault.json"),
    ...(fs.existsSync(path.join(dir, override)) ? read(override) : {}),
  };
}

export const isLocal = (network: string) => network === "hardhat" || network === "localhost";
