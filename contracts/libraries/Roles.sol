// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @dev Role ids shared by the vault and the contracts that defer to its access control.
///      Values are unchanged since V1, do not edit.
library Roles {
    /// Moves funds between idle and strategies.
    bytes32 internal constant STRATEGIST = keccak256("STRATEGIST_ROLE");
    /// Runs the routine jobs: reports, compounding, queue processing.
    bytes32 internal constant KEEPER = keccak256("KEEPER_ROLE");
    /// Can pause. Unpausing is left to the admin.
    bytes32 internal constant GUARDIAN = keccak256("GUARDIAN_ROLE");
    bytes32 internal constant UPGRADER = keccak256("UPGRADER_ROLE");
}
