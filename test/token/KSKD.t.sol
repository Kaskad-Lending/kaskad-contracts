// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KSKD} from "../../src/KSKD.sol";

contract KSKDTest is Test {
    KSKD internal token;
    address internal multisig = address(0xCAFE);

    function setUp() public {
        token = new KSKD(multisig);
    }

    function testFullSupplyToMultisig() public view {
        uint256 supply = token.TOTAL_SUPPLY();
        assertEq(supply, 1_000_000_000 ether);
        assertEq(token.totalSupply(), supply);
        assertEq(token.balanceOf(multisig), supply);
    }

    function testMetadata() public view {
        assertEq(token.name(), "Kaskad");
        assertEq(token.symbol(), "KSKD");
        assertEq(token.decimals(), 18);
    }

    function testBurnReducesSupply() public {
        vm.prank(multisig);
        token.burn(1 ether);
        assertEq(token.totalSupply(), token.TOTAL_SUPPLY() - 1 ether);
        assertEq(token.balanceOf(multisig), token.TOTAL_SUPPLY() - 1 ether);
    }

    function testBurnRevertsOnInsufficientBalance() public {
        address poor = address(0xBEEF);
        vm.prank(poor);
        vm.expectRevert();
        token.burn(1 wei);
    }

    function testPermitGrantsAllowance() public {
        uint256 ownerKey = 0xA11CE;
        address owner = vm.addr(ownerKey);
        address spender = address(0x5EAD);
        uint256 value = 100 ether;
        uint256 deadline = block.timestamp + 1 hours;

        vm.prank(multisig);
        token.transfer(owner, value);

        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                owner,
                spender,
                value,
                token.nonces(owner),
                deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, digest);

        token.permit(owner, spender, value, deadline, v, r, s);

        assertEq(token.allowance(owner, spender), value);
        assertEq(token.nonces(owner), 1);
    }

    function testPermitRevertsAfterDeadline() public {
        uint256 ownerKey = 0xA11CE;
        address owner = vm.addr(ownerKey);
        address spender = address(0x5EAD);
        uint256 deadline = block.timestamp + 1 hours;

        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                owner,
                spender,
                1 ether,
                token.nonces(owner),
                deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, digest);

        vm.warp(deadline + 1);
        vm.expectRevert();
        token.permit(owner, spender, 1 ether, deadline, v, r, s);
    }
}
