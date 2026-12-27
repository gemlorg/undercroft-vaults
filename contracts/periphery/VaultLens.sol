// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IStrategy} from "../interfaces/IStrategy.sol";
import {IUndercroftVault} from "../interfaces/IUndercroftVault.sol";
import {IWithdrawalQueue} from "../interfaces/IWithdrawalQueue.sol";

/// @notice Batched reads for the frontend. Holds no state, redeploy freely.
contract VaultLens {
    struct StrategyView {
        address strategy;
        bool active;
        uint256 debt;
        uint256 debtLimit;
        uint256 value;
        uint256 liquidity;
    }

    struct VaultView {
        uint256 totalAssets;
        uint256 totalSupply;
        uint256 pricePerShare;
        uint256 idle;
        uint256 lockedProfit;
        uint256 unrealisedLoss;
        uint256 availableLiquidity;
        uint256 queuedAssets;
        StrategyView[] strategies;
    }

    struct Position {
        uint256 shares;
        uint256 assets;
        uint256 withdrawableNow;
        uint256 queuedShares;
        uint256 claimable;
        uint256[] openRequests;
    }

    function vaultView(IUndercroftVault vault) external view returns (VaultView memory v) {
        v.totalAssets = vault.totalAssets();
        v.totalSupply = vault.totalSupply();
        v.pricePerShare = vault.pricePerShare();
        v.idle = vault.totalIdle();
        v.lockedProfit = vault.lockedProfitNow();
        v.unrealisedLoss = vault.unrealisedLoss();
        v.availableLiquidity = vault.availableLiquidity();
        v.queuedAssets = vault.queuedAssets();

        address[] memory list = vault.strategies();
        v.strategies = new StrategyView[](list.length);
        for (uint256 i = 0; i < list.length; i++) {
            IUndercroftVault.StrategyParams memory params = vault.strategyParams(list[i]);
            v.strategies[i] = StrategyView({
                strategy: list[i],
                active: params.active,
                debt: params.debt,
                debtLimit: params.debtLimit,
                value: IStrategy(list[i]).totalAssets(),
                liquidity: IStrategy(list[i]).availableLiquidity()
            });
        }
    }

    function position(IUndercroftVault vault, address user) external view returns (Position memory p) {
        p.shares = vault.balanceOf(user);
        p.assets = vault.convertToAssets(p.shares);
        p.withdrawableNow = vault.maxWithdraw(user);

        IWithdrawalQueue queue = IWithdrawalQueue(vault.withdrawalQueue());
        p.openRequests = queue.openRequestsOf(user);
        for (uint256 i = 0; i < p.openRequests.length; i++) {
            IWithdrawalQueue.Request memory request = queue.getRequest(p.openRequests[i]);
            p.queuedShares += request.shares;
            p.claimable += request.claimable;
        }
    }
}
