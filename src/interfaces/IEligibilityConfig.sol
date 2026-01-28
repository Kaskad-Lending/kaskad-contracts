// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IEligibilityConfig {
    function supplierMinDepositUsd() external view returns (uint256);
    function supplierUptimeThresholdBps() external view returns (uint16);
    function borrowerLtvThresholdBps() external view returns (uint16);
    function borrowerUptimeThresholdBps() external view returns (uint16);
}

