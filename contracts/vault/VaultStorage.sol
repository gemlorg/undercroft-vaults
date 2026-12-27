// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";
import {IWithdrawalQueue} from "../interfaces/IWithdrawalQueue.sol";

/**
 * @dev Storage of the vault proxy. APPEND ONLY.
 *
 * Never reorder, retype or remove a variable. A new version gets a new VaultStorageVn contract that is
 * inherited after the existing ones. The OpenZeppelin parents use namespaced storage (ERC-7201), so slot 0
 * is the first variable below.
 */
abstract contract VaultStorageV1 {
    mapping(address strategy => IUndercroftVault.StrategyParams) internal _strategyParams;

    /// Strategies in the order they are drawn from on withdrawal.
    address[] internal _strategies;

    /// Sum of every strategy's `debt`.
    uint256 public totalDebt;

    /// Profit withheld from the share price as of `lastReport`. See `lockedProfitNow` for the current value.
    uint256 public lockedProfit;

    uint64 public lastReport;

    /// Seconds over which `lockedProfit` is released.
    uint64 public profitUnlockPeriod;

    uint16 public performanceFeeBps;

    address public feeRecipient;

    uint256 public depositCap;

    uint256[43] private __gapV1;
}

abstract contract VaultStorageV2 {
    IWithdrawalQueue public withdrawalQueue;

    uint64 public lastFeeAccrual;

    uint16 public managementFeeBps;

    /// Highest price per share (RAY) that performance fees have been taken on.
    uint256 public highWaterMark;

    uint256[48] private __gapV2;
}
