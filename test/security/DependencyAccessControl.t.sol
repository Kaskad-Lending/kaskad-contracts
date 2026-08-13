// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {KaskadStrategy} from "../../src/dao/KaskadStrategy.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {CommunityRoundVesting} from "../../src/vesting/CommunityRoundVesting.sol";
import {Basket4626} from "../../src/utils/Basket4626.sol";
import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {KSKD} from "../../src/KSKD.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {BaseTest, MockAaveOracle} from "../BaseTest.t.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";

contract DependencyAccessControlTest is BaseTest {
    address internal admin = address(this);
    address internal attacker = address(0xBAD);
    address internal oldContract = address(0xA11CE);
    address internal newContract = address(0xB0B);
    address internal user = address(0xCAFE);

    function testRewardsControllerActivityTrackerHandoffBlocksOldAndAttacker() public {
        KSKD kskd = new KSKD(admin);
        address oldTracker = address(new DependencyTrackerMock());
        address newTracker = address(new DependencyTrackerMock());
        KaskadRewardsController controller = new KaskadRewardsController(
            address(0xE1), address(oracle), address(0xE2), address(kskd), block.timestamp, 30 days, admin, admin
        );
        controller.initialize(oldTracker);

        vm.prank(attacker);
        vm.expectRevert();
        controller.setActivityTracker(newTracker);

        controller.setActivityTracker(newTracker);

        vm.prank(oldTracker);
        vm.expectRevert(KaskadRewardsController.ActivityTrackerUnauthorized.selector);
        controller.recordUndistributed(address(kskd), 1 ether);

        vm.prank(newTracker);
        controller.recordUndistributed(address(kskd), 1 ether);

        assertEq(controller.undistributedPerEpoch(controller.current(), address(kskd)), 1 ether);
    }

    function testActivityTrackerRewardsControllerHandoffBlocksOldAndAttacker() public {
        KaskadActivityTracker tracker = new KaskadActivityTracker(
            IKaskadStrategy(address(0xE2)), KaskadRewardsController(oldContract), block.timestamp, 30 days, admin
        );

        vm.prank(attacker);
        vm.expectRevert();
        tracker.setRewardsController(newContract);

        tracker.setRewardsController(newContract);

        vm.prank(oldContract);
        vm.expectRevert(KaskadActivityTracker.OnlyRewardsController.selector);
        tracker.registerRewardActivation(address(0x1), address(0x2), 0, 0);

        vm.prank(newContract);
        tracker.registerRewardActivation(address(0x1), address(0x2), 0, 0);

        assertTrue(tracker.rewardActivationRegistered(address(0x1), address(0x2)));
    }

    function testStrategyActivityTrackerHandoffBlocksOldAndAttacker() public {
        ERC20Mintable basketToken = new ERC20Mintable("Basket", "B", 18);
        KSKD kskd = new KSKD(admin);
        KaskadStrategy strategy = new KaskadStrategy(basketToken, kskd, provider, admin, block.timestamp, 30 days);
        strategy.initialize(KaskadGovernor(address(0xA0)), address(0xB0));
        strategy.setActivityTracker(oldContract);

        vm.prank(attacker);
        vm.expectRevert();
        strategy.setActivityTracker(newContract);

        strategy.setActivityTracker(newContract);

        vm.prank(oldContract);
        vm.expectRevert(KaskadStrategy.StrategyOnlyActivityTracker.selector);
        strategy.resetSupplierEligibility(user);

        vm.prank(newContract);
        strategy.resetSupplierEligibility(user);
    }

    function testEmissionManagerRewardsControllerHandoffUpdatesAuthorizedCaller() public {
        KSKDEmissionVault vault = new KSKDEmissionVault(block.timestamp, 30 days);
        KSKD kskd = new KSKD(address(vault));
        DependencyStrategy strategy = new DependencyStrategy();
        EmissionManager manager =
            new EmissionManager(admin, vault, address(strategy), address(kskd), block.timestamp, 30 days);
        vault.initialize(IERC20(address(kskd)), address(manager));
        manager.initialize(oldContract);

        assertEq(manager.rewardsController(), oldContract);

        vm.prank(attacker);
        vm.expectRevert();
        manager.setRewardsController(newContract);

        manager.setRewardsController(newContract);
        assertEq(manager.rewardsController(), newContract);

        vm.prank(oldContract);
        vm.expectRevert(EmissionManager.UnauthorizedCaller.selector);
        manager.maybeDistributeEpoch(0);

        vm.prank(attacker);
        vm.expectRevert(EmissionManager.UnauthorizedCaller.selector);
        manager.maybeDistributeEpoch(0);

        vm.prank(newContract);
        assertTrue(manager.maybeDistributeEpoch(0));
    }

    function testEmissionVaultManagerHandoffBlocksOldAndAttacker() public {
        KSKDEmissionVault vault = new KSKDEmissionVault(block.timestamp, 30 days);
        ERC20Mintable kskd = new ERC20Mintable("KSKD", "K", 18);
        kskd.mint(address(vault), 1_000_000 ether);
        vault.initialize(kskd, oldContract);

        vm.prank(attacker);
        vm.expectRevert();
        vault.setEmissionManager(newContract);

        vault.setEmissionManager(newContract);
        assertEq(vault.emissionManager(), newContract);

        vm.prank(oldContract);
        vm.expectRevert(KSKDEmissionVault.UnauthorizedCaller.selector);
        vault.pullForEpoch(0, user);

        vm.prank(attacker);
        vm.expectRevert(KSKDEmissionVault.UnauthorizedCaller.selector);
        vault.pullForEpoch(0, user);

        vm.prank(newContract);
        uint256 amount = vault.pullForEpoch(0, user);
        assertGt(amount, 0);
    }

    function testOnlyDefaultAdminCanChangeRoleAdminAndNewAdminControlsRole() public {
        ERC20Mintable kskd = new ERC20Mintable("KSKD", "K", 18);
        CommunityRoundVesting vesting = new CommunityRoundVesting(kskd, admin);
        bytes32 adminRole = vesting.ADMIN_ROLE();
        bytes32 roleManagerRole = keccak256("ROLE_MANAGER_ROLE");
        address roleManager = address(0xB055);

        vm.prank(attacker);
        vm.expectRevert();
        vesting.setRoleAdmin(adminRole, roleManagerRole);

        vm.prank(attacker);
        vm.expectRevert();
        vesting.grantRole(roleManagerRole, attacker);

        vesting.grantRole(roleManagerRole, roleManager);
        vesting.setRoleAdmin(adminRole, roleManagerRole);

        vm.expectRevert();
        vesting.grantRole(adminRole, newContract);

        vm.prank(roleManager);
        vesting.grantRole(adminRole, newContract);

        assertTrue(vesting.hasRole(adminRole, newContract));
    }

    function testAuxiliaryDependencySettersAreAdminOnly() public {
        ERC20Mintable token = new ERC20Mintable("Token", "T", 18);
        address[] memory tokens = new address[](1);
        tokens[0] = address(token);
        Basket4626 basket = new Basket4626("Basket", "BASK", tokens, oracle, admin);
        MockAaveOracle newOracle = new MockAaveOracle();

        vm.prank(attacker);
        vm.expectRevert();
        basket.setOracle(address(newOracle));
        basket.setOracle(address(newOracle));
        assertEq(address(basket.oracle()), address(newOracle));

        SupplyAdjustment adjustment = new SupplyAdjustment();
        adjustment.initialize(KSKD(address(new ERC20Mintable("KSKD", "K", 18))), oracle, basket, admin);

        vm.prank(attacker);
        vm.expectRevert();
        adjustment.setOracle(address(oracle));
        adjustment.setOracle(address(oracle));
        assertEq(address(adjustment.ORACLE()), address(oracle));

    }
}

contract DependencyTrackerMock {}

contract DependencyStrategy {
    function emissionSplitBps() external pure returns (uint16) {
        return 5000;
    }
}
