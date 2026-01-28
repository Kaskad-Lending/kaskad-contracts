// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IDaoRevenueSplitter {
    error ZeroAddress();
    error ZeroAmount();
    error ZeroReceiver();
    error RangeOutOfBounds();

    event SplitExecuted(
        uint256 amountIn,
        uint256 toVoters,
        uint256 toBuyback,
        uint256 toTreasury,
        uint256 toCoreFunding
    );
    event CashflowToVotersUpdated(uint16 bps);
    event CoreFundingUpdated(uint16 bps);
    event TreasuryUpdated(address treasury);
    event CoreFundingWalletUpdated(address wallet);
    event SupplyAdjustmentUpdated(address supplyAdjustment);

    function setCashflowToVotersBps(uint16 bps) external;
    function setCoreFundingBps(uint16 bps) external;
    function setCoreFundingWallet(address wallet) external;
    function setTreasury(address treasury_) external;
    function setSupplyAdjustment(address supplyAdjustment_) external;
    function split(uint256 basketShares, address receiver) external;
}

