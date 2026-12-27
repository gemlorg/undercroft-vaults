// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

/// @notice Vault surface used by the queue, the strategies and the lens.
/// @dev The vault does not inherit this: half of these are public variables in VaultStorage and Solidity will
///      not let those implement an interface from another base. Keep the two in sync by hand.
interface IUndercroftVault is IERC4626, IAccessControl {
    struct StrategyParams {
        bool active;
        uint40 lastReport;
        uint128 debt;
        uint128 debtLimit;
    }

    function strategyParams(address strategy) external view returns (StrategyParams memory);

    function strategies() external view returns (address[] memory);

    function totalDebt() external view returns (uint256);

    function totalIdle() external view returns (uint256);

    function pricePerShare() external view returns (uint256);

    function lockedProfitNow() external view returns (uint256);

    function unrealisedLoss() external view returns (uint256);

    function availableLiquidity() external view returns (uint256);

    function withdrawalQueue() external view returns (address);

    function queuedAssets() external view returns (uint256);
}
