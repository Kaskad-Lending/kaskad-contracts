// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SupplyAdjustmentV2} from "../../src/utils/SupplyAdjustmentV2.sol";

contract BurnableToken is ERC20 {
    constructor() ERC20("KSKD", "KSKD") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }
}

contract PlainToken is ERC20 {
    constructor() ERC20("USDT", "USDT") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract SupplyAdjustmentV2Test is Test {
    SupplyAdjustmentV2 sa;
    BurnableToken kskd;
    PlainToken usdt;
    address keeper = makeAddr("keeper");
    address guardian = makeAddr("guardian");

    function setUp() public {
        kskd = new BurnableToken();
        usdt = new PlainToken();
        sa = new SupplyAdjustmentV2(address(kskd), keeper, guardian);

        usdt.mint(address(sa), 1_000e6);
        kskd.mint(keeper, 10_000e18);
        vm.prank(keeper);
        kskd.approve(address(sa), type(uint256).max);
    }

    function testBuybackBurnsAndReleases() public {
        uint256 supplyBefore = kskd.totalSupply();
        vm.prank(keeper);
        sa.buybackAndBurn(address(usdt), 400e6, 5_000e18);

        assertEq(kskd.totalSupply(), supplyBefore - 5_000e18, "KSKD burned");
        assertEq(usdt.balanceOf(keeper), 400e6, "assets released to keeper");
        assertEq(usdt.balanceOf(address(sa)), 600e6);
    }

    function testOnlyOwner() public {
        vm.prank(makeAddr("rando"));
        vm.expectRevert();
        sa.buybackAndBurn(address(usdt), 1, 1);
    }

    function testGuards() public {
        vm.startPrank(keeper);
        vm.expectRevert(SupplyAdjustmentV2.ZeroAmount.selector);
        sa.buybackAndBurn(address(usdt), 0, 1);
        vm.expectRevert(SupplyAdjustmentV2.ZeroAmount.selector);
        sa.buybackAndBurn(address(usdt), 1, 0);
        vm.expectRevert(abi.encodeWithSelector(SupplyAdjustmentV2.InsufficientBalance.selector, address(usdt)));
        sa.buybackAndBurn(address(usdt), 2_000e6, 1e18);
        vm.stopPrank();
    }

    function testGuardianRescue() public {
        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustmentV2.NotGuardian.selector);
        sa.rescueTo(address(usdt), keeper, 1);

        vm.prank(guardian);
        sa.rescueTo(address(usdt), makeAddr("daoReserve"), 1_000e6);
        assertEq(usdt.balanceOf(makeAddr("daoReserve")), 1_000e6);
        assertEq(usdt.balanceOf(address(sa)), 0);
    }

    function testOwnershipTwoStep() public {
        vm.prank(keeper);
        sa.transferOwnership(makeAddr("newBot"));
        assertEq(sa.owner(), keeper);
        vm.prank(makeAddr("newBot"));
        sa.acceptOwnership();
        assertEq(sa.owner(), makeAddr("newBot"));
    }
}
