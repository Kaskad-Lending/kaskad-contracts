// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployKaskadTokenomics, KaskadEmissionDeployment} from "../../script/DeployKaskadTokenomics.s.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";

contract DeployKaskadTokenomicsHarness is DeployKaskadTokenomics {
    function deploy(DeployConfig memory config) external returns (DeployedContracts memory) {
        _validateConfig(config);
        return _deploy(config);
    }

    function validate(DeployConfig memory config) external view {
        _validateConfig(config);
    }

    function deployUnchecked(DeployConfig memory config) external returns (DeployedContracts memory) {
        return _deploy(config);
    }
}

contract DeploymentEpochMock {
    uint256 public immutable START_TIMESTAMP;
    uint256 public immutable DURATION;

    constructor(uint256 startTimestamp, uint256 duration) {
        START_TIMESTAMP = startTimestamp;
        DURATION = duration;
    }
}

contract DeploymentVaultMock is DeploymentEpochMock {
    address public emissionManager;
    address public kskd;

    constructor(uint256 startTimestamp, uint256 duration, address manager, address token)
        DeploymentEpochMock(startTimestamp, duration)
    {
        emissionManager = manager;
        kskd = token;
    }
}

contract DeploymentStrategyMock is DeploymentEpochMock {
    address public kskd;
    address public governor;
    address public activityTracker;
    address public addressesProvider;

    constructor(uint256 startTimestamp, uint256 duration, address token, address provider)
        DeploymentEpochMock(startTimestamp, duration)
    {
        kskd = token;
        addressesProvider = provider;
    }

    function setWiring(address governor_, address tracker) external {
        governor = governor_;
        activityTracker = tracker;
    }

    function setAddressesProvider(address provider) external {
        addressesProvider = provider;
    }
}

contract DeploymentProviderMock {
    address private pool;
    address private oracle;

    constructor(address oracle_) {
        oracle = oracle_;
    }

    function setPool(address pool_) external {
        pool = pool_;
    }

    function setPriceOracle(address oracle_) external {
        oracle = oracle_;
    }

    function getPool() external view returns (address) {
        return pool;
    }

    function getPriceOracle() external view returns (address) {
        return oracle;
    }
}

contract DeploymentPoolMock {
    address public immutable ADDRESSES_PROVIDER;
    address private immutable reserve;

    constructor(address provider, address reserve_) {
        ADDRESSES_PROVIDER = provider;
        reserve = reserve_;
    }

    function getReservesList() external view returns (address[] memory) {
        if (reserve == address(0)) return new address[](0);
        address[] memory reserves = new address[](1);
        reserves[0] = reserve;
        return reserves;
    }
}

contract DeploymentCollectorMock {
    bytes32 public immutable FUNDS_ADMIN_ROLE;
    address private immutable admin;
    bytes32 private immutable fundsAdminRoleAdmin;

    constructor(bytes32 role, address admin_, bytes32 roleAdmin) {
        FUNDS_ADMIN_ROLE = role;
        admin = admin_;
        fundsAdminRoleAdmin = roleAdmin;
    }

    function hasRole(bytes32 role, address account) external view returns (bool) {
        return role == bytes32(0) && account == admin;
    }

    function getRoleAdmin(bytes32 role) external view returns (bytes32) {
        return role == FUNDS_ADMIN_ROLE ? fundsAdminRoleAdmin : bytes32(0);
    }
}

contract DeploymentTrackerMock is DeploymentEpochMock {
    address public REWARDS;
    address public STRATEGY;

    constructor(uint256 startTimestamp, uint256 duration, address rewards, address strategy)
        DeploymentEpochMock(startTimestamp, duration)
    {
        REWARDS = rewards;
        STRATEGY = strategy;
    }
}

contract DeploymentGovernorMock is DeploymentEpochMock {
    address public strategy;

    constructor(uint256 startTimestamp, uint256 duration, address strategy_)
        DeploymentEpochMock(startTimestamp, duration)
    {
        strategy = strategy_;
    }
}

contract DeploymentLegacyRewardsMock {
    uint256 public immutable START_TIMESTAMP;
    uint256 public immutable DURATION;
    address public immutable EMISSION_MANAGER;
    address public immutable ORACLE;
    address public immutable strategy;
    address public immutable KSKD_TOKEN;
    address private immutable asset;

    constructor(
        uint256 startTimestamp,
        uint256 duration,
        address manager,
        address oracle,
        address strategy_,
        address token,
        address asset_
    ) {
        START_TIMESTAMP = startTimestamp;
        DURATION = duration;
        EMISSION_MANAGER = manager;
        ORACLE = oracle;
        strategy = strategy_;
        KSKD_TOKEN = token;
        asset = asset_;
    }

    function getAssetsList() external view returns (address[] memory) {
        address[] memory assets = new address[](1);
        assets[0] = asset;
        return assets;
    }
}

contract DeployKaskadTokenomicsTest is Test {
    DeployKaskadTokenomicsHarness internal deployer;
    address internal previousController;

    function setUp() public {
        deployer = new DeployKaskadTokenomicsHarness();
        KaskadRewardsController probe = new KaskadRewardsController(
            address(1), address(2), address(3), address(4), block.timestamp, 30 days, address(this), address(this)
        );
        previousController = probe.PREVIOUS_CONTROLLER();
    }

    function testDeploysCurrentStackWithoutCutover() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        address vaultManagerBefore = DeploymentVaultMock(config.vault).emissionManager();
        address trackerRewardsBefore = DeploymentTrackerMock(config.tracker).REWARDS();

        DeployKaskadTokenomics.DeployedContracts memory deployed = deployer.deploy(config);

        assertEq(deployed.emissionManager.owner(), config.admin);
        assertEq(address(deployed.emissionManager.vault()), config.vault);
        assertEq(address(deployed.emissionManager.strategy()), config.strategy);
        assertEq(deployed.emissionManager.kskdToken(), config.kskd);
        assertEq(address(deployed.emissionManager.oracle()), config.oracle);
        assertEq(deployed.emissionManager.START_TIMESTAMP(), config.epochStartTimestamp);
        assertEq(deployed.emissionManager.DURATION(), config.epochDuration);
        assertEq(deployed.emissionManager.rewardsController(), address(deployed.rewardsController));

        assertEq(deployed.rewardsController.owner(), config.admin);
        assertEq(deployed.rewardsController.EMISSION_MANAGER(), address(deployed.emissionManager));
        assertEq(address(deployed.rewardsController.ORACLE()), config.oracle);
        assertEq(address(deployed.rewardsController.strategy()), config.strategy);
        assertEq(address(deployed.rewardsController.KSKD_TOKEN()), config.kskd);
        assertEq(deployed.rewardsController.pauser(), config.pauser);
        assertEq(address(deployed.rewardsController.activityTracker()), address(0));

        assertEq(deployed.supplyAdjustment.owner(), config.keeper);
        assertEq(address(deployed.supplyAdjustment.kskd()), config.kskd);
        assertEq(deployed.supplyAdjustment.guardian(), config.guardian);

        assertEq(deployed.feeDistributor.owner(), config.admin);
        assertEq(address(deployed.feeDistributor.pool()), config.pool);
        assertEq(address(deployed.feeDistributor.collector()), config.collector);
        assertEq(deployed.feeDistributor.kskd(), config.kskd);
        assertEq(address(deployed.feeDistributor.governor()), config.governor);
        assertEq(address(deployed.feeDistributor.tracker()), config.tracker);
        assertEq(address(deployed.feeDistributor.rewardsController()), config.currentRewardsController);
        assertEq(deployed.feeDistributor.operationalTreasury(), config.operationalTreasury);
        assertEq(deployed.feeDistributor.supplyAdjustment(), address(deployed.supplyAdjustment));
        assertEq(deployed.feeDistributor.coreWallet(), config.coreWallet);
        assertEq(deployed.feeDistributor.daoReserve(), config.daoReserve);

        assertEq(DeploymentVaultMock(config.vault).emissionManager(), vaultManagerBefore);
        assertEq(DeploymentTrackerMock(config.tracker).REWARDS(), trackerRewardsBefore);
    }

    function testRejectsZeroAddressConfig() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.tracker = address(0);

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsInvalidEpochDuration() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.epochDuration = 1 days - 1;

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);

        config.epochDuration = 365 days + 1;
        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsWrongChain() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.expectedChainId = block.chainid + 1;

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsMismatchedEpochConfig() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.epochStartTimestamp += 1;

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsMismatchedPreviousController() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.currentRewardsController = address(
            new DeploymentLegacyRewardsMock(
                config.epochStartTimestamp,
                config.epochDuration,
                DeploymentVaultMock(config.vault).emissionManager(),
                config.oracle,
                config.strategy,
                config.kskd,
                makeAddr("otherAsset")
            )
        );

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.deployUnchecked(config);
    }

    function testRejectsMismatchedPoolProvider() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        address provider = DeploymentPoolMock(config.pool).ADDRESSES_PROVIDER();
        DeploymentProviderMock(provider).setPool(makeAddr("otherPool"));

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsInvalidCollectorRole() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.collector = address(new DeploymentCollectorMock(bytes32("OTHER_ROLE"), config.admin, bytes32(0)));

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsCollectorWithoutAdminAuthority() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.collector =
            address(new DeploymentCollectorMock(bytes32("FUNDS_ADMIN"), makeAddr("otherAdmin"), bytes32(0)));

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsMismatchedMarketOracle() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        address provider = DeploymentPoolMock(config.pool).ADDRESSES_PROVIDER();
        DeploymentProviderMock(provider).setPriceOracle(address(new DeploymentEpochMock(block.timestamp, 30 days)));

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsUnexpectedFundsAdminRoleAdmin() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.collector =
            address(new DeploymentCollectorMock(bytes32("FUNDS_ADMIN"), config.admin, bytes32("OTHER_ADMIN")));

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsMismatchedStrategyProvider() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        DeploymentStrategyMock(config.strategy).setAddressesProvider(address(new DeploymentProviderMock(config.oracle)));

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsPoolWithoutReserves() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        DeploymentProviderMock provider = new DeploymentProviderMock(config.oracle);
        config.pool = address(new DeploymentPoolMock(address(provider), address(0)));
        provider.setPool(config.pool);
        DeploymentStrategyMock(config.strategy).setAddressesProvider(address(provider));

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testRejectsNonContractPool() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        config.pool = makeAddr("pool");

        vm.expectRevert(DeployKaskadTokenomics.InvalidConfig.selector);
        deployer.validate(config);
    }

    function testAtomicDeploymentInitcodeFitsEip3860() public {
        DeployKaskadTokenomics.DeployConfig memory config = _config();
        uint256 initcodeSize = type(KaskadEmissionDeployment).creationCode.length + abi.encode(config).length;

        assertLe(initcodeSize, 49_152);
    }

    function _config() internal returns (DeployKaskadTokenomics.DeployConfig memory config) {
        config.expectedChainId = block.chainid;
        config.admin = makeAddr("admin");
        config.pauser = makeAddr("pauser");
        config.keeper = makeAddr("keeper");
        config.guardian = makeAddr("guardian");
        config.operationalTreasury = makeAddr("operationalTreasury");
        config.coreWallet = makeAddr("coreWallet");
        config.daoReserve = makeAddr("daoReserve");
        config.epochStartTimestamp = block.timestamp;
        config.epochDuration = 30 days;

        config.kskd = address(new DeploymentEpochMock(block.timestamp, 30 days));
        config.oracle = address(new DeploymentEpochMock(block.timestamp, 30 days));
        DeploymentProviderMock provider = new DeploymentProviderMock(config.oracle);
        config.pool = address(new DeploymentPoolMock(address(provider), makeAddr("reserve")));
        provider.setPool(config.pool);
        config.collector = address(new DeploymentCollectorMock(bytes32("FUNDS_ADMIN"), config.admin, bytes32(0)));
        address currentEmissionManager = address(new DeploymentEpochMock(block.timestamp, 30 days));
        config.strategy = address(
            new DeploymentStrategyMock(config.epochStartTimestamp, config.epochDuration, config.kskd, address(provider))
        );
        DeploymentLegacyRewardsMock legacy = new DeploymentLegacyRewardsMock(
            config.epochStartTimestamp,
            config.epochDuration,
            currentEmissionManager,
            config.oracle,
            config.strategy,
            config.kskd,
            makeAddr("asset")
        );
        vm.etch(previousController, address(legacy).code);
        config.currentRewardsController = previousController;
        config.tracker = address(
            new DeploymentTrackerMock(
                config.epochStartTimestamp, config.epochDuration, config.currentRewardsController, config.strategy
            )
        );
        config.governor =
            address(new DeploymentGovernorMock(config.epochStartTimestamp, config.epochDuration, config.strategy));
        DeploymentStrategyMock(config.strategy).setWiring(config.governor, config.tracker);
        config.vault = address(
            new DeploymentVaultMock(
                config.epochStartTimestamp, config.epochDuration, currentEmissionManager, config.kskd
            )
        );
    }
}
