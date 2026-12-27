import "@nomicfoundation/hardhat-toolbox";
import "@openzeppelin/hardhat-upgrades";
import * as dotenv from "dotenv";
import { HardhatUserConfig } from "hardhat/config";

dotenv.config();

const { RPC_URL, DEPLOYER_KEY, ETHERSCAN_API_KEY, REPORT_GAS } = process.env;

const config: HardhatUserConfig = {
  solidity: {
    version: "0.8.28",
    settings: {
      evmVersion: "cancun",
      optimizer: { enabled: true, runs: 200 },
    },
  },
  networks: {
    localhost: { url: "http://127.0.0.1:8545" },
    // only defined when .env has an RPC url, so that a missing file does not break local work
    ...(RPC_URL ? { live: { url: RPC_URL, accounts: DEPLOYER_KEY ? [DEPLOYER_KEY] : [] } } : {}),
  },
  gasReporter: { enabled: REPORT_GAS === "true" },
  etherscan: { apiKey: ETHERSCAN_API_KEY ?? "" },
  typechain: { outDir: "typechain-types", target: "ethers-v6" },
};

export default config;
