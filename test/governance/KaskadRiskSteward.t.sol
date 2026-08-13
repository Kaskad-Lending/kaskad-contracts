// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadRiskSteward, ISafe} from "../../src/access/KaskadRiskSteward.sol";
import {P256Verifier} from "../../src/access/P256Verifier.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";

contract MockSafe is ISafe {
    mapping(address => bool) internal _owner;

    function set(address a, bool v) external {
        _owner[a] = v;
    }

    function isOwner(address a) external view returns (bool) {
        return _owner[a];
    }
}

contract MockTarget {
    uint256 public value;
    address public lastCaller;

    function setValue(uint256 v) external {
        value = v;
        lastCaller = msg.sender;
    }

    function boom() external pure {
        revert("boom");
    }
}

contract KaskadRiskStewardTest is Test {
    KaskadRiskSteward steward;
    P256Verifier verifier;
    MockSafe safe;
    MockTarget target;

    address owner = address(0xA11CE);
    bytes4 constant SET_VALUE = MockTarget.setValue.selector;
    bytes constant CDJ_PREFIX = '{"type":"webauthn.get","challenge":"';
    bytes constant CDJ_POST = '","origin":"https://kaskad.test","crossOrigin":false}';
    bytes32 constant RP_ID_HASH = sha256(bytes("kaskad.test"));
    uint256 constant P256_N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551;

    uint256 constant d1 = 0x1a11;
    uint256 constant d2 = 0x2b22;
    uint256 constant d3 = 0x3c33;
    address s1 = address(0x51);
    address s2 = address(0x52);
    address s3 = address(0x53);
    bytes32 x1;
    bytes32 y1;
    bytes32 x2;
    bytes32 y2;
    bytes32 x3;
    bytes32 y3;

    function setUp() public {
        verifier = new P256Verifier();
        safe = new MockSafe();
        target = new MockTarget();
        safe.set(s1, true);
        safe.set(s2, true);
        safe.set(s3, true);
        (x1, y1) = _pub(d1);
        (x2, y2) = _pub(d2);
        (x3, y3) = _pub(d3);

        vm.prank(owner);
        steward = new KaskadRiskSteward(owner, address(safe), address(verifier), RP_ID_HASH);

        vm.startPrank(owner);
        steward.setSelector(SET_VALUE, address(target), true);
        steward.setDelegate(x1, y1, s1, true);
        steward.setDelegate(x2, y2, s2, true);
        steward.setDelegate(x3, y3, s3, true);
        steward.setThreshold(2);
        vm.stopPrank();
    }

    function _pub(uint256 d) internal pure returns (bytes32, bytes32) {
        (uint256 x, uint256 y) = vm.publicKeyP256(d);
        return (bytes32(x), bytes32(y));
    }

    function _body(uint256 v) internal pure returns (bytes memory) {
        return abi.encodeCall(MockTarget.setValue, (v));
    }

    function _lowS(bytes32 s) internal pure returns (bytes32) {
        return uint256(s) > P256_N / 2 ? bytes32(P256_N - uint256(s)) : s;
    }

    function _authData(bytes32 rpHash, bytes1 flags) internal pure returns (bytes memory) {
        return abi.encodePacked(rpHash, flags, bytes4(0));
    }

    function _msgHash(bytes memory body, uint256 nonce, bytes memory authData, bytes memory post)
        internal
        view
        returns (bytes32)
    {
        bytes32 challenge = steward.challengeFor(address(target), body, nonce);
        bytes memory cdj = bytes.concat(CDJ_PREFIX, bytes(Base64.encodeURL(abi.encodePacked(challenge))), post);
        return sha256(bytes.concat(authData, abi.encodePacked(sha256(cdj))));
    }

    function _authFull(
        uint256 d,
        bytes32 x,
        bytes32 y,
        bytes memory body,
        uint256 nonce,
        bytes32 rpHash,
        bytes1 flags,
        bytes memory post
    ) internal view returns (KaskadRiskSteward.Auth memory a) {
        bytes memory authData = _authData(rpHash, flags);
        (bytes32 r, bytes32 s) = vm.signP256(d, _msgHash(body, nonce, authData, post));
        a.keyId = keccak256(abi.encode(x, y));
        a.authenticatorData = authData;
        a.clientDataPost = post;
        a.r = r;
        a.s = _lowS(s);
    }

    function _auth(uint256 d, bytes32 x, bytes32 y, bytes memory body, uint256 nonce)
        internal
        view
        returns (KaskadRiskSteward.Auth memory)
    {
        return _authFull(d, x, y, body, nonce, RP_ID_HASH, bytes1(0x05), CDJ_POST);
    }

    function _sorted(KaskadRiskSteward.Auth memory a, KaskadRiskSteward.Auth memory b)
        internal
        pure
        returns (KaskadRiskSteward.Auth[] memory out)
    {
        out = new KaskadRiskSteward.Auth[](2);
        if (a.keyId < b.keyId) {
            out[0] = a;
            out[1] = b;
        } else {
            out[0] = b;
            out[1] = a;
        }
    }

    function test_Config_OnlyOwner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        steward.setSelector(SET_VALUE, address(target), true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        steward.setDelegate(x1, y1, s1, true);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        steward.setThreshold(1);
    }

    function test_SetDelegate_RequiresSafeOwner() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.NotSafeOwner.selector, address(0xBEEF)));
        steward.setDelegate(x1, y1, address(0xBEEF), true);
    }

    function test_Bijection_ReassignEvictsOldKey() public {
        (bytes32 nx, bytes32 ny) = _pub(0xBEEF);
        vm.prank(owner);
        steward.setDelegate(nx, ny, s1, true);
        (,, address ownerOfOld) = steward.delegates(keccak256(abi.encode(x1, y1)));
        assertEq(ownerOfOld, address(0), "old key still bound");
        assertEq(steward.keyOfOwner(s1), keccak256(abi.encode(nx, ny)));
    }

    function test_Bijection_NoDoubleVote() public {
        (bytes32 nx, bytes32 ny) = _pub(0xBEEF);
        vm.prank(owner);
        steward.setDelegate(nx, ny, s1, true);
        bytes memory body = _body(7);
        KaskadRiskSteward.Auth[] memory auths = _sorted(_auth(d1, x1, y1, body, 1), _auth(0xBEEF, nx, ny, body, 1));
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.ThresholdNotMet.selector, 1, 2));
        steward.execute(address(target), body, 1, auths);
    }

    function test_Execute_Happy() public {
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth[] memory auths = _sorted(_auth(d1, x1, y1, body, 1), _auth(d2, x2, y2, body, 1));
        steward.execute(address(target), body, 1, auths);
        assertEq(target.value(), 42);
        assertEq(target.lastCaller(), address(steward));
        assertTrue(steward.usedNonce(1));
    }

    function test_Execute_BelowThreshold() public {
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth[] memory auths = new KaskadRiskSteward.Auth[](1);
        auths[0] = _auth(d1, x1, y1, body, 1);
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.ThresholdNotMet.selector, 1, 2));
        steward.execute(address(target), body, 1, auths);
    }

    function test_Execute_SkipsStaleOwner() public {
        safe.set(s2, false);
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth[] memory a12 = _sorted(_auth(d1, x1, y1, body, 1), _auth(d2, x2, y2, body, 1));
        KaskadRiskSteward.Auth[] memory a13 = _sorted(_auth(d1, x1, y1, body, 1), _auth(d3, x3, y3, body, 1));
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.ThresholdNotMet.selector, 1, 2));
        steward.execute(address(target), body, 1, a12);
        steward.execute(address(target), body, 1, a13);
        assertEq(target.value(), 42);
    }

    function test_Execute_BadSignatureSkipped() public {
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth memory good = _auth(d1, x1, y1, body, 1);
        KaskadRiskSteward.Auth memory bad = _auth(d2, x2, y2, body, 1);
        bad.clientDataPost = '","origin":"https://evil.test"}';
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.ThresholdNotMet.selector, 1, 2));
        steward.execute(address(target), body, 1, _sorted(good, bad));
    }

    function test_Execute_WrongRpIdSkipped() public {
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth memory good = _auth(d1, x1, y1, body, 1);
        KaskadRiskSteward.Auth memory wrong =
            _authFull(d2, x2, y2, body, 1, sha256(bytes("evil.test")), bytes1(0x05), CDJ_POST);
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.ThresholdNotMet.selector, 1, 2));
        steward.execute(address(target), body, 1, _sorted(good, wrong));
    }

    function test_Execute_MissingUserVerifiedSkipped() public {
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth memory good = _auth(d1, x1, y1, body, 1);

        KaskadRiskSteward.Auth memory noUv = _authFull(d2, x2, y2, body, 1, RP_ID_HASH, bytes1(0x01), CDJ_POST);
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.ThresholdNotMet.selector, 1, 2));
        steward.execute(address(target), body, 1, _sorted(good, noUv));
    }

    function test_Execute_UnregisteredKeySkipped() public {
        bytes memory body = _body(42);
        (bytes32 ux2, bytes32 uy2) = _pub(0xDEAD);
        KaskadRiskSteward.Auth memory good = _auth(d1, x1, y1, body, 1);
        KaskadRiskSteward.Auth memory unreg = _auth(0xDEAD, ux2, uy2, body, 1);
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.ThresholdNotMet.selector, 1, 2));
        steward.execute(address(target), body, 1, _sorted(good, unreg));
    }

    function test_Execute_UnsortedRejected() public {
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth[] memory ok = _sorted(_auth(d1, x1, y1, body, 1), _auth(d2, x2, y2, body, 1));
        KaskadRiskSteward.Auth[] memory bad = new KaskadRiskSteward.Auth[](2);
        bad[0] = ok[1];
        bad[1] = ok[0];
        vm.expectRevert(KaskadRiskSteward.SignersNotSorted.selector);
        steward.execute(address(target), body, 1, bad);
    }

    function test_Execute_NonceReplayRejected() public {
        bytes memory body = _body(42);
        steward.execute(address(target), body, 1, _sorted(_auth(d1, x1, y1, body, 1), _auth(d2, x2, y2, body, 1)));
        KaskadRiskSteward.Auth[] memory again = _sorted(_auth(d1, x1, y1, body, 1), _auth(d2, x2, y2, body, 1));
        vm.expectRevert(abi.encodeWithSelector(KaskadRiskSteward.NonceUsed.selector, 1));
        steward.execute(address(target), body, 1, again);
    }

    function test_Execute_SelectorNotAllowed() public {
        bytes memory body = abi.encodeWithSignature("boom()");
        KaskadRiskSteward.Auth[] memory a = _sorted(_auth(d1, x1, y1, body, 1), _auth(d2, x2, y2, body, 1));
        vm.expectRevert(
            abi.encodeWithSelector(
                KaskadRiskSteward.CallNotAllowed.selector, address(target), bytes4(keccak256("boom()"))
            )
        );
        steward.execute(address(target), body, 1, a);
    }

    function test_Execute_NotConfiguredWhenThresholdZero() public {
        vm.prank(owner);
        KaskadRiskSteward fresh = new KaskadRiskSteward(owner, address(safe), address(verifier), RP_ID_HASH);
        vm.prank(owner);
        fresh.setSelector(SET_VALUE, address(target), true);
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth[] memory none = new KaskadRiskSteward.Auth[](0);
        vm.expectRevert(KaskadRiskSteward.NotConfigured.selector);
        fresh.execute(address(target), body, 1, none);
    }

    function test_Execute_BadTargetSelf() public {
        bytes memory body = _body(42);
        KaskadRiskSteward.Auth[] memory none = new KaskadRiskSteward.Auth[](0);
        vm.expectRevert(KaskadRiskSteward.BadTarget.selector);
        steward.execute(address(steward), body, 1, none);
    }

    function test_Execute_BubblesTargetRevert() public {
        bytes memory body = abi.encodeWithSignature("boom()");
        vm.prank(owner);
        steward.setSelector(bytes4(keccak256("boom()")), address(target), true);
        KaskadRiskSteward.Auth[] memory a = _sorted(_auth(d1, x1, y1, body, 1), _auth(d2, x2, y2, body, 1));
        vm.expectRevert(bytes("boom"));
        steward.execute(address(target), body, 1, a);
    }

    function test_RenounceDisabled() public {
        vm.prank(owner);
        vm.expectRevert(KaskadRiskSteward.RenounceDisabled.selector);
        steward.renounceOwnership();
    }

    function test_Ownable2Step_Handover() public {
        address newOwner = address(0xC0FFEE);
        vm.prank(owner);
        steward.transferOwnership(newOwner);
        assertEq(steward.owner(), owner);
        vm.prank(newOwner);
        steward.acceptOwnership();
        assertEq(steward.owner(), newOwner);
    }
}
