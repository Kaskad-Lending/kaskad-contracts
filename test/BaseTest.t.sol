// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20Mintable} from "../src/mocks/ERC20Mintable.sol";
import {MockPriceOracle} from "../src/mocks/MockPriceOracle.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IScaledBalanceToken} from "@aave-v3-origin/src/contracts/interfaces/IScaledBalanceToken.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {PriceOracleSentinel} from "@aave-v3-origin/src/contracts/misc/PriceOracleSentinel.sol";
import {SequencerOracle} from "@aave-v3-origin/src/contracts/mocks/oracle/SequencerOracle.sol";

// Base test fixture with shared mocks
contract BaseTest is Test {
    ERC20Mintable internal token18;
    ERC20Mintable internal token6;
    MockAaveOracle internal oracle;
    MockPoolAddressesProvider internal provider;
    MockPool internal pool;
    MockDataProvider internal dataProvider;
    PriceOracleSentinel internal sentinel;
    SequencerOracle internal sequencer;

    function setUp() public virtual {
        vm.warp(100 days);
        token18 = new ERC20Mintable("Token18", "T18", 18);
        token6 = new ERC20Mintable("Token6", "T6", 6);
        oracle = new MockAaveOracle();
        pool = new MockPool();
        dataProvider = new MockDataProvider();
        provider = new MockPoolAddressesProvider(
            address(pool),
            address(dataProvider),
            address(oracle)
        );
        oracle.setAddressesProvider(provider);

        // Deploy L2 Sequencer & Sentinel
        sequencer = new SequencerOracle(address(this));
        // Set sequencer UP (0) and grace period passed
        sequencer.setAnswer(false, block.timestamp - 3601);

        sentinel = new PriceOracleSentinel(
            provider,
            sequencer,
            3600 // 1 hour grace period
        );
        provider.setPriceOracleSentinel(address(sentinel));
    }

    function addReserve(
        address underlying,
        address aToken,
        address vToken,
        uint256 price
    ) internal {
        pool.setReserves(underlying);
        dataProvider.setReserveTokens(underlying, aToken, vToken);
        oracle.setAssetPrice(underlying, price);
    }
}

// Minimal Aave oracle mock
contract MockAaveOracle is IAaveOracle {
    mapping(address => uint256) public prices;
    address public fallbackOracle;
    IPoolAddressesProvider public provider;

    function setAssetPrice(address asset, uint256 price) external {
        prices[asset] = price;
    }

    function getAssetPrice(
        address asset
    ) external view override returns (uint256) {
        return prices[asset];
    }

    function getAssetsPrices(
        address[] memory assets
    ) external view override returns (uint256[] memory) {
        uint256[] memory out = new uint256[](assets.length);
        for (uint256 i; i < assets.length; ++i) {
            out[i] = prices[assets[i]];
        }
        return out;
    }

    function BASE_CURRENCY() external pure override returns (address) {
        return address(0);
    }

    function BASE_CURRENCY_UNIT() external pure override returns (uint256) {
        return 1e8;
    }

    function ADDRESSES_PROVIDER()
        external
        view
        override
        returns (IPoolAddressesProvider)
    {
        return provider;
    }

    function getSourceOfAsset(
        address
    ) external pure override returns (address) {
        return address(0);
    }

    function setAssetSources(
        address[] calldata,
        address[] calldata
    ) external override {}

    function setFallbackOracle(address fallbackOracle_) external override {
        fallbackOracle = fallbackOracle_;
    }

    function getFallbackOracle() external view override returns (address) {
        return fallbackOracle;
    }

    function setAddressesProvider(IPoolAddressesProvider provider_) external {
        provider = provider_;
    }
}

// Minimal addresses provider mock
contract MockPoolAddressesProvider is IPoolAddressesProvider {
    address private pool;
    address private dataProvider;
    address private oracle;

    constructor(address pool_, address dataProvider_, address oracle_) {
        pool = pool_;
        dataProvider = dataProvider_;
        oracle = oracle_;
    }

    function setPool(address pool_) external {
        pool = pool_;
    }

    function setPoolDataProvider(address dataProvider_) external {
        dataProvider = dataProvider_;
    }

    function setPriceOracle(address oracle_) external {
        oracle = oracle_;
    }

    function getMarketId() external pure returns (string memory) {
        return "MOCK";
    }

    function setMarketId(string calldata) external {}

    function getAddress(bytes32) external view returns (address) {
        return address(0);
    }

    function setAddress(bytes32, address) external {}

    function setAddressAsProxy(bytes32, address) external {}

    function getPool() external view override returns (address) {
        return pool;
    }

    function setPoolImpl(address) external {}

    function getPoolConfigurator() external view returns (address) {
        return address(0);
    }

    function setPoolConfiguratorImpl(address) external {}

    function getPoolDataProvider() external view override returns (address) {
        return dataProvider;
    }

    function getPriceOracle() external view override returns (address) {
        return oracle;
    }

    function getACLManager() external view returns (address) {
        return address(0);
    }

    function setACLManager(address) external {}

    function getACLAdmin() external view returns (address) {
        return address(0);
    }

    function setACLAdmin(address) external {}

    address private sentinel;

    function setPriceOracleSentinel(address sentinel_) external {
        sentinel = sentinel_;
    }

    function getPriceOracleSentinel() external view returns (address) {
        return sentinel;
    }
}

// Pool mock exposing only used getters
contract MockPool {
    struct AccountData {
        uint256 collateralBase;
        uint256 debtBase;
        uint256 ltv;
    }

    address[] private reserves;
    mapping(address => AccountData) public accountData;

    function setReserves(address reserve) external {
        reserves.push(reserve);
    }

    function setAccountData(
        address user,
        uint256 collateralBase,
        uint256 debtBase,
        uint256 ltv
    ) external {
        accountData[user] = AccountData(collateralBase, debtBase, ltv);
    }

    function getReservesList() external view returns (address[] memory) {
        return reserves;
    }

    function getUserAccountData(
        address user
    )
        external
        view
        returns (
            uint256 collateralBase,
            uint256 debtBase,
            uint256 availableBorrowsBase,
            uint256 currentLiquidationThreshold,
            uint256 ltv,
            uint256 healthFactor
        )
    {
        AccountData memory d = accountData[user];
        return (d.collateralBase, d.debtBase, 0, 0, d.ltv, 0);
    }
}

// Data provider mock
contract MockDataProvider {
    struct ReserveTokens {
        address aToken;
        address vToken;
    }

    mapping(address => ReserveTokens) public tokens;

    function setReserveTokens(
        address reserve,
        address aToken,
        address vToken
    ) external {
        tokens[reserve] = ReserveTokens({aToken: aToken, vToken: vToken});
    }

    function getReserveTokensAddresses(
        address reserve
    )
        external
        view
        returns (
            address aToken,
            address stableDebtToken,
            address variableDebtToken
        )
    {
        ReserveTokens memory r = tokens[reserve];
        return (r.aToken, address(0), r.vToken);
    }
}

// Simple scaled token mock
contract MockScaledToken is ERC20, IScaledBalanceToken {
    uint8 private immutable dec;
    mapping(address => uint256) internal prevIndex;

    constructor(
        string memory name_,
        string memory symbol_,
        uint8 decimals_
    ) ERC20(name_, symbol_) {
        dec = decimals_;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function decimals() public view override returns (uint8) {
        return dec;
    }

    function scaledBalanceOf(address user) external view returns (uint256) {
        return balanceOf(user);
    }

    function scaledTotalSupply() external view returns (uint256) {
        return totalSupply();
    }

    function getScaledUserBalanceAndSupply(
        address user
    ) external view returns (uint256, uint256) {
        return (balanceOf(user), totalSupply());
    }

    function getPreviousIndex(address user) external view returns (uint256) {
        return prevIndex[user];
    }
}
