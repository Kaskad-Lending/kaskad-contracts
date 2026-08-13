// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";

interface ISafe {
    function isOwner(address owner) external view returns (bool);
}

interface IP256Verifier {
    function verify(bytes32 h, bytes32 r, bytes32 s, bytes32 x, bytes32 y) external view returns (bool);
}

contract KaskadRiskSteward is Ownable2Step, ReentrancyGuard {
    ISafe public immutable safe;
    IP256Verifier public immutable p256;

    bytes32 public immutable rpIdHash;

    bytes32 private constant ACTION_TAG = keccak256("KaskadRiskSteward.Action.v1");

    bytes private constant CDJ_PREFIX = '{"type":"webauthn.get","challenge":"';

    struct Delegate {
        bytes32 x;
        bytes32 y;
        address safeOwner;
    }

    struct Auth {
        bytes32 keyId;
        bytes authenticatorData;
        bytes clientDataPost;
        bytes32 r;
        bytes32 s;
    }

    mapping(bytes32 => Delegate) public delegates;

    mapping(address => bytes32) public keyOfOwner;

    mapping(address => mapping(bytes4 => bool)) public allowedCall;

    uint256 public threshold;

    mapping(uint256 => bool) public usedNonce;

    error ZeroAddress();
    error NoChange();
    error InvalidThreshold();
    error LengthMismatch();
    error BadCalldata();
    error BadTarget();
    error CallNotAllowed(address target, bytes4 selector);
    error NonceUsed(uint256 nonce);
    error NotConfigured();
    error SignersNotSorted();
    error NotSafeOwner(address account);
    error ThresholdNotMet(uint256 got, uint256 need);
    error RenounceDisabled();

    event SelectorSet(address indexed target, bytes4 indexed selector, bool enabled);
    event DelegateSet(bytes32 indexed keyId, address indexed safeOwner, bool enabled);
    event ThresholdSet(uint256 threshold);
    event Executed(address indexed target, bytes4 indexed selector, uint256 indexed nonce, address relayer);

    constructor(address initialOwner, address safe_, address p256_, bytes32 rpIdHash_) Ownable(initialOwner) {
        if (safe_ == address(0) || p256_ == address(0)) revert ZeroAddress();
        safe = ISafe(safe_);
        p256 = IP256Verifier(p256_);
        rpIdHash = rpIdHash_;
    }

    function setSelector(bytes4 selector, address target, bool enabled) external onlyOwner {
        allowedCall[target][selector] = enabled;
        emit SelectorSet(target, selector, enabled);
    }

    function setSelectors(bytes4[] calldata selectors, address[] calldata targets, bool[] calldata enabled)
        external
        onlyOwner
    {
        uint256 n = selectors.length;
        if (targets.length != n || enabled.length != n) revert LengthMismatch();
        for (uint256 i; i < n; ++i) {
            allowedCall[targets[i]][selectors[i]] = enabled[i];
            emit SelectorSet(targets[i], selectors[i], enabled[i]);
        }
    }

    function setDelegate(bytes32 x, bytes32 y, address safeOwner, bool enabled) external onlyOwner {
        bytes32 keyId = keccak256(abi.encode(x, y));
        if (enabled) {
            if (safeOwner == address(0)) revert ZeroAddress();
            if (!safe.isOwner(safeOwner)) revert NotSafeOwner(safeOwner);
            bytes32 prevKey = keyOfOwner[safeOwner];
            if (prevKey != bytes32(0)) delete delegates[prevKey];
            address prevOwner = delegates[keyId].safeOwner;
            if (prevOwner != address(0)) delete keyOfOwner[prevOwner];
            delegates[keyId] = Delegate(x, y, safeOwner);
            keyOfOwner[safeOwner] = keyId;
            emit DelegateSet(keyId, safeOwner, true);
        } else {
            address s = delegates[keyId].safeOwner;
            if (s == address(0)) revert NoChange();
            if (keyOfOwner[s] == keyId) delete keyOfOwner[s];
            delete delegates[keyId];
            emit DelegateSet(keyId, s, false);
        }
    }

    function setThreshold(uint256 newThreshold) external onlyOwner {
        if (newThreshold == 0) revert InvalidThreshold();
        threshold = newThreshold;
        emit ThresholdSet(newThreshold);
    }

    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }

    function challengeFor(address target, bytes calldata body, uint256 nonce) public view returns (bytes32) {
        return keccak256(abi.encode(ACTION_TAG, block.chainid, address(this), target, keccak256(body), nonce));
    }

    function execute(address target, bytes calldata body, uint256 nonce, Auth[] calldata auths) external nonReentrant {
        if (body.length < 4) revert BadCalldata();
        if (target == address(0) || target == address(this)) revert BadTarget();
        bytes4 selector = bytes4(body[:4]);
        if (!allowedCall[target][selector]) revert CallNotAllowed(target, selector);
        if (usedNonce[nonce]) revert NonceUsed(nonce);
        uint256 need = threshold;
        if (need == 0) revert NotConfigured();

        bytes memory challengeB64 = bytes(Base64.encodeURL(abi.encodePacked(challengeFor(target, body, nonce))));

        bytes32 last = bytes32(0);
        uint256 count;
        uint256 n = auths.length;
        for (uint256 i; i < n; ++i) {
            Auth calldata a = auths[i];
            if (a.keyId <= last) revert SignersNotSorted();
            last = a.keyId;
            Delegate storage d = delegates[a.keyId];
            address s = d.safeOwner;
            if (s == address(0)) continue;
            if (!safe.isOwner(s)) continue;
            if (!_verify(a, challengeB64, d.x, d.y)) continue;
            unchecked {
                ++count;
            }
        }
        if (count < need) revert ThresholdNotMet(count, need);

        usedNonce[nonce] = true;
        (bool ok, bytes memory ret) = target.call(body);
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        emit Executed(target, selector, nonce, msg.sender);
    }

    function _verify(Auth calldata a, bytes memory challengeB64, bytes32 x, bytes32 y) internal view returns (bool) {
        bytes calldata ad = a.authenticatorData;
        if (ad.length < 37) return false;
        bytes32 rpHash;
        assembly {
            rpHash := calldataload(ad.offset)
        }
        if (rpHash != rpIdHash) return false;
        if (uint8(ad[32]) & 0x05 != 0x05) return false;

        bytes memory cdj = bytes.concat(CDJ_PREFIX, challengeB64, a.clientDataPost);
        bytes32 msgHash = sha256(bytes.concat(a.authenticatorData, abi.encodePacked(sha256(cdj))));
        return p256.verify(msgHash, a.r, a.s, x, y);
    }
}
