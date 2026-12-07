// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

// OpenZeppelin uniswap-hooks v1.3.0 (b5f1057): BaseHook.sol:37, BaseOverrideFee.sol:24
import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {BaseOverrideFee} from "@openzeppelin/uniswap-hooks/src/fee/BaseOverrideFee.sol";
// Uniswap v4-core
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

/// @dev The call a v4-periphery router answers so a hook can learn who called it
///      (v4-periphery src/interfaces/IMsgSender.sol:6). Declared here: same selector, no dependency.
interface IMsgSender {
    function msgSender() external view returns (address);
}

/// @dev ERC-721 `balanceOf`, the only call the hook makes on iNFT_7857 and THOT (both ERC-721:
///      contracts/inft4/src/iNFT_7857.sol:86, contracts/inft4/src/THOT_v1.sol:36, THOT_v2.sol:33).
interface IERC721Balance {
    function balanceOf(address owner) external view returns (uint256);
}

/// @title  AgentHolderFeeHook: a Uniswap v4 fee hook. Holders of an agent token pay less.
/// @notice Every swap pays `baseFee`. A holder's swap pays `holderFee`.
///         A holder is an address that holds an iNFT (iNFT_7857) or a THOT, or that is the ERC-6551 account of one.
///         The fee is returned from `beforeSwap` with the override flag, so the pool must be created with
///         `LPFeeLibrary.DYNAMIC_FEE_FLAG`. `afterInitialize` rejects any other pool.
///
/// @dev    The swapper is the address the hook judges. `sender` in `beforeSwap` is the PoolManager's caller,
///         which is usually a router, not the person. So:
///           1. A trusted router (`trustedRouter0..2`, fixed at deploy) is asked `msgSender()`, and that address
///              is judged. The router is trusted to answer honestly: the list is immutable and short.
///           2. Any other `sender` is judged as itself. A contract that swaps directly gets the discount if it
///              holds the token. An untrusted router is never asked, so it cannot lie a stranger into it.
///         The ERC-6551 account case is the agent's treasury: an iNFTAccount holds the agent's earnings, while
///         the iNFT itself is held by the agent's owner.
///
///         No owner, no setters, no upgrade: every parameter is immutable. The hook keeps no state.
///         Lookups are `staticcall`s with a gas cap. A token or router that reverts or returns nonsense yields
///         the base fee, never a reverted swap.
///
///         Not addressed (uniswap/hook/README.md, "Risks"): a holder can route other people's swaps through a
///         contract it owns and share its discount; a quoter that simulates through a router not on the list
///         quotes the base fee.
contract AgentHolderFeeHook is BaseOverrideFee {
    /// @notice Deploy-time configuration, in a struct to keep the constructor's stack small.
    /// @param baseFee               Fee for everyone, in hundredths of a bip (3000 = 0.30%).
    /// @param holderFee             Fee for holders, in hundredths of a bip; at most baseFee.
    /// @param inft                  The iNFT_7857 contract on this chain. Required.
    /// @param thot                  The THOT contract on this chain. Zero is: none.
    /// @param accountRegistry       The ERC-6551 registry. Zero is: no account path.
    /// @param accountImplementation The ERC-6551 account implementation (iNFTAccount). Zero iff the registry is.
    /// @param trustedRouters        Up to three routers that implement IMsgSender honestly.
    struct Config {
        uint24 baseFee;
        uint24 holderFee;
        address inft;
        address thot;
        address accountRegistry;
        address accountImplementation;
        address[] trustedRouters;
    }

    uint256 public constant MAX_TRUSTED_ROUTERS = 3;

    /// @dev Gas forwarded to each balanceOf / msgSender lookup. An ERC-721 balanceOf costs ~2.6k cold.
    uint256 private constant LOOKUP_GAS = 50_000;

    /// @dev ERC-6551 account runtime: a 45-byte ERC-1167 proxy (0x2d), then a 128-byte footer
    ///      (salt, chainId, tokenContract, tokenId): 0xad bytes in all
    ///      (EIP-6551; contracts/inft4/src/ERC6551Registry.sol:49-64).
    uint256 private constant ACCOUNT_CODE_SIZE = 0xad;
    uint256 private constant ACCOUNT_FOOTER_OFFSET = 0x2d;

    uint24 public immutable baseFee;
    uint24 public immutable holderFee;
    address public immutable inft;
    address public immutable thot;
    address public immutable accountRegistry;
    address public immutable accountImplementation;
    address public immutable trustedRouter0;
    address public immutable trustedRouter1;
    address public immutable trustedRouter2;

    error FeeTooLarge(uint24 fee);
    error HolderFeeAboveBaseFee(uint24 holderFee, uint24 baseFee);
    error ZeroINFT();
    error AccountConfigIncomplete();
    error TooManyRouters(uint256 count);
    error ZeroRouter();

    constructor(IPoolManager poolManager_, Config memory config) BaseHook(poolManager_) {
        if (config.baseFee > LPFeeLibrary.MAX_LP_FEE) revert FeeTooLarge(config.baseFee);
        if (config.holderFee > config.baseFee) revert HolderFeeAboveBaseFee(config.holderFee, config.baseFee);
        if (config.inft == address(0)) revert ZeroINFT();
        if ((config.accountRegistry == address(0)) != (config.accountImplementation == address(0))) {
            revert AccountConfigIncomplete();
        }
        uint256 n = config.trustedRouters.length;
        if (n > MAX_TRUSTED_ROUTERS) revert TooManyRouters(n);
        for (uint256 i; i < n; ++i) {
            if (config.trustedRouters[i] == address(0)) revert ZeroRouter();
        }

        baseFee = config.baseFee;
        holderFee = config.holderFee;
        inft = config.inft;
        thot = config.thot;
        accountRegistry = config.accountRegistry;
        accountImplementation = config.accountImplementation;
        trustedRouter0 = n > 0 ? config.trustedRouters[0] : address(0);
        trustedRouter1 = n > 1 ? config.trustedRouters[1] : address(0);
        trustedRouter2 = n > 2 ? config.trustedRouters[2] : address(0);
    }

    // ───────────────────────────── permissions ─────────────────────────────

    /// @notice afterInitialize rejects pools without a dynamic fee (BaseOverrideFee.sol:35-43).
    ///         beforeSwap sets the fee.
    ///         The deployed address must carry exactly these flags: AFTER_INITIALIZE_FLAG | BEFORE_SWAP_FLAG
    ///         (1 << 12 | 1 << 7 = 0x1080 in its low 14 bits). BaseHook's constructor checks it.
    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: true,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // ───────────────────────────── the fee ─────────────────────────────

    /// @dev Called by BaseOverrideFee._beforeSwap (BaseOverrideFee.sol:56-65), which validates the fee and
    ///      returns it with LPFeeLibrary.OVERRIDE_FEE_FLAG. `sender` is the PoolManager's caller.
    function _getFee(address sender, PoolKey calldata, SwapParams calldata, bytes calldata)
        internal
        view
        override
        returns (uint24)
    {
        return isHolder(resolveSwapper(sender)) ? holderFee : baseFee;
    }

    // ───────────────────────────── views ─────────────────────────────

    /// @notice The fee a swap by `swapper` pays, once the swapper is resolved (for quoting off chain).
    function feeForSwapper(address swapper) external view returns (uint24) {
        return isHolder(swapper) ? holderFee : baseFee;
    }

    /// @notice Whether `router` is one of the routers whose `msgSender()` the hook believes.
    function isTrustedRouter(address router) public view returns (bool) {
        return router != address(0) && (router == trustedRouter0 || router == trustedRouter1 || router == trustedRouter2);
    }

    /// @notice The address the hook judges for a swap whose PoolManager caller is `sender`.
    /// @dev    For a trusted router this is its `msgSender()`. A router that clears it (HolderSwapRouter does)
    ///         answers address(0) outside a swap, so the base fee applies.
    function resolveSwapper(address sender) public view returns (address) {
        return isTrustedRouter(sender) ? _reportedSender(sender) : sender;
    }

    /// @notice Whether `account` holds an iNFT or THOT, or is the canonical ERC-6551 account of one.
    function isHolder(address account) public view returns (bool) {
        if (account == address(0)) return false;
        if (_holds(inft, account)) return true;
        address thot_ = thot;
        if (thot_ != address(0) && _holds(thot_, account)) return true;
        return _isBoundAccount(account);
    }

    // ───────────────────────────── internals ─────────────────────────────

    /// @dev `balanceOf(who) > 0` on `token`, false if the call reverts or returns fewer than 32 bytes.
    ///      Copies at most 32 bytes of return data, so a hostile token cannot return-bomb the swap.
    function _holds(address token, address who) private view returns (bool yes) {
        bytes4 selector = IERC721Balance.balanceOf.selector;
        assembly ("memory-safe") {
            mstore(0x00, selector)
            mstore(0x04, who)
            let ok := staticcall(LOOKUP_GAS, token, 0x00, 0x24, 0x00, 0x20)
            yes := and(ok, and(gt(returndatasize(), 31), gt(mload(0x00), 0)))
        }
    }

    /// @dev The trusted router's `msgSender()`, or address(0) if the call fails or the word is not an address.
    function _reportedSender(address router) private view returns (address) {
        bytes4 selector = IMsgSender.msgSender.selector;
        uint256 raw;
        bool ok;
        assembly ("memory-safe") {
            mstore(0x00, selector)
            // Two statements on purpose: Yul evaluates arguments right to left, so returndatasize() inside
            // the same and(...) as the staticcall would be read before the call.
            ok := staticcall(LOOKUP_GAS, router, 0x00, 0x04, 0x00, 0x20)
            ok := and(ok, gt(returndatasize(), 31))
            if ok { raw := mload(0x00) }
        }
        if (!ok || raw >> 160 != 0) return address(0);
        return address(uint160(raw));
    }

    /// @dev True is: `account` is the ERC-6551 account the registry deploys for an iNFT or THOT token on this chain
    ///      with the trusted implementation. Reads salt and token from the account's own code footer, then
    ///      recomputes the CREATE2 address. A match proves the registry deployed exactly that proxy, so the token's
    ///      holder controls the account through `accountImplementation`.
    function _isBoundAccount(address account) private view returns (bool) {
        address registry = accountRegistry;
        if (registry == address(0)) return false;
        if (account.code.length != ACCOUNT_CODE_SIZE) return false;

        bytes32 salt;
        uint256 chainId;
        uint256 rawToken;
        uint256 tokenId;
        assembly ("memory-safe") {
            let p := mload(0x40) // scratch past the free pointer; nothing is allocated
            extcodecopy(account, p, ACCOUNT_FOOTER_OFFSET, 0x80)
            salt := mload(p)
            chainId := mload(add(p, 0x20))
            rawToken := mload(add(p, 0x40))
            tokenId := mload(add(p, 0x60))
        }
        if (chainId != block.chainid || rawToken >> 160 != 0) return false;
        address tokenContract = address(uint160(rawToken));
        if (tokenContract != inft && (thot == address(0) || tokenContract != thot)) return false;

        bytes32 codeHash = keccak256(
            abi.encodePacked(
                hex"3d60ad80600a3d3981f3363d3d373d3d3d363d73",
                accountImplementation,
                hex"5af43d82803e903d91602b57fd5bf3",
                abi.encode(salt, chainId, tokenContract, tokenId)
            )
        );
        address expected = address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), registry, salt, codeHash)))));
        return expected == account;
    }
}
