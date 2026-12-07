// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {BaseOverrideFee} from "@openzeppelin/uniswap-hooks/src/fee/BaseOverrideFee.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHolderFeeHook} from "./interfaces/IHolderFeeHook.sol";

/// @title  HolderFeeHook: a Uniswap v4 fee hook. A recognised holding pays less.
/// @notice Every swap pays `baseFee`. A swapper that meets one or more of up to four holdings pays the lowest fee
///         among those it meets. A holding is a token, a least balance and a fee, so one token listed twice with
///         a larger balance and a smaller fee makes a ladder. The token may be an ERC-20 (for example one a
///         bridge mints on this chain) or an ERC-721; the hook asks only `balanceOf`.
///         The pool must be created with `LPFeeLibrary.DYNAMIC_FEE_FLAG`; `afterInitialize` rejects any other.
///
/// @dev    This is AgentHolderFeeHook made general: named holdings with least balances and their own fees in
///         place of one fee for two fixed NFT contracts. The resolution of the swapper is the same:
///           1. A trusted router (up to three, fixed at deploy) is asked `msgSender()` and that address is judged.
///           2. Any other PoolManager caller is judged as itself.
///         An ERC-6551 account bound to a token id of a holding's token meets that holding when its least
///         balance is 1: the account stands for the holder of one token. It does not meet a larger least balance.
///
///         No owner, no setters, no upgrade, no state. Lookups are `staticcall`s with a gas cap; a token or
///         router that reverts or answers nonsense yields the base fee, never a reverted swap.
///
///         Not addressed: a balance can be lent for the length of a swap, and a holder can swap for others
///         through a contract it owns. A least balance raises the cost of both; it does not end them. The loss
///         per swap is bounded at `baseFee` less the holding's fee, and the pool's LPs bear it.
/// @author Professor Codephreak
contract HolderFeeHook is BaseOverrideFee, IHolderFeeHook {
    /// @param baseFee               Fee for everyone, in hundredths of a bip.
    /// @param holdings              One to four recognised holdings.
    /// @param accountRegistry       The ERC-6551 registry. Zero is: no account path.
    /// @param accountImplementation The ERC-6551 account implementation. Zero if and only if the registry is.
    /// @param trustedRouters        Up to three routers that answer `msgSender()` honestly.
    struct Config {
        uint24 baseFee;
        Holding[] holdings;
        address accountRegistry;
        address accountImplementation;
        address[] trustedRouters;
    }

    uint256 public constant MAX_HOLDINGS = 4;
    uint256 public constant MAX_TRUSTED_ROUTERS = 3;

    /// @dev Gas forwarded to each balanceOf / msgSender lookup.
    uint256 private constant LOOKUP_GAS = 50_000;
    /// @dev ERC-6551 account runtime: a 45-byte ERC-1167 proxy, then a 128-byte footer (salt, chainId, token, id).
    uint256 private constant ACCOUNT_CODE_SIZE = 0xad;
    uint256 private constant ACCOUNT_FOOTER_OFFSET = 0x2d;

    uint24 public immutable baseFee;
    uint256 public immutable holdingCount;
    address public immutable accountRegistry;
    address public immutable accountImplementation;
    address public immutable trustedRouter0;
    address public immutable trustedRouter1;
    address public immutable trustedRouter2;

    address private immutable _token0;
    address private immutable _token1;
    address private immutable _token2;
    address private immutable _token3;
    uint256 private immutable _min0;
    uint256 private immutable _min1;
    uint256 private immutable _min2;
    uint256 private immutable _min3;
    uint24 private immutable _fee0;
    uint24 private immutable _fee1;
    uint24 private immutable _fee2;
    uint24 private immutable _fee3;

    constructor(IPoolManager poolManager_, Config memory config) BaseHook(poolManager_) {
        if (config.baseFee > LPFeeLibrary.MAX_LP_FEE) revert FeeTooLarge(config.baseFee);
        uint256 n = config.holdings.length;
        if (n == 0) revert NoHoldings();
        if (n > MAX_HOLDINGS) revert TooManyHoldings(n);
        for (uint256 i; i < n; ++i) {
            Holding memory h = config.holdings[i];
            if (h.token == address(0)) revert ZeroHoldingToken(i);
            if (h.minBalance == 0) revert ZeroMinBalance(i);
            if (h.fee > config.baseFee) revert HoldingFeeAboveBaseFee(i, h.fee, config.baseFee);
        }
        if ((config.accountRegistry == address(0)) != (config.accountImplementation == address(0))) {
            revert AccountConfigIncomplete();
        }
        uint256 r = config.trustedRouters.length;
        if (r > MAX_TRUSTED_ROUTERS) revert TooManyRouters(r);
        for (uint256 i; i < r; ++i) {
            if (config.trustedRouters[i] == address(0)) revert ZeroRouter();
        }

        baseFee = config.baseFee;
        holdingCount = n;
        accountRegistry = config.accountRegistry;
        accountImplementation = config.accountImplementation;
        trustedRouter0 = r > 0 ? config.trustedRouters[0] : address(0);
        trustedRouter1 = r > 1 ? config.trustedRouters[1] : address(0);
        trustedRouter2 = r > 2 ? config.trustedRouters[2] : address(0);

        Holding memory none;
        Holding memory h0 = config.holdings[0];
        Holding memory h1 = n > 1 ? config.holdings[1] : none;
        Holding memory h2 = n > 2 ? config.holdings[2] : none;
        Holding memory h3 = n > 3 ? config.holdings[3] : none;
        (_token0, _min0, _fee0) = (h0.token, h0.minBalance, h0.fee);
        (_token1, _min1, _fee1) = (h1.token, h1.minBalance, h1.fee);
        (_token2, _min2, _fee2) = (h2.token, h2.minBalance, h2.fee);
        (_token3, _min3, _fee3) = (h3.token, h3.minBalance, h3.fee);
    }

    // ───────────────────────────── permissions ─────────────────────────────

    /// @notice afterInitialize rejects pools without a dynamic fee; beforeSwap sets the fee. The deployed address
    ///         must carry exactly AFTER_INITIALIZE_FLAG | BEFORE_SWAP_FLAG (0x1080) in its low 14 bits.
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

    /// @dev Called by BaseOverrideFee._beforeSwap, which returns the fee with LPFeeLibrary.OVERRIDE_FEE_FLAG.
    function _getFee(address sender, PoolKey calldata, SwapParams calldata, bytes calldata)
        internal
        view
        override
        returns (uint24)
    {
        return feeForSwapper(resolveSwapper(sender));
    }

    // ───────────────────────────── views ─────────────────────────────

    /// @inheritdoc IHolderFeeHook
    function holding(uint256 index) public view returns (Holding memory h) {
        if (index >= holdingCount) return h;
        if (index == 0) return Holding(_token0, _min0, _fee0);
        if (index == 1) return Holding(_token1, _min1, _fee1);
        if (index == 2) return Holding(_token2, _min2, _fee2);
        return Holding(_token3, _min3, _fee3);
    }

    /// @inheritdoc IHolderFeeHook
    function feeForSwapper(address swapper) public view returns (uint24 fee) {
        fee = baseFee;
        if (swapper == address(0)) return fee;
        uint256 n = holdingCount;
        for (uint256 i; i < n; ++i) {
            Holding memory h = holding(i);
            if (h.fee < fee && _meets(h, swapper)) fee = h.fee;
        }
    }

    /// @inheritdoc IHolderFeeHook
    function isHolder(address account) external view returns (bool) {
        if (account == address(0)) return false;
        uint256 n = holdingCount;
        for (uint256 i; i < n; ++i) {
            if (_meets(holding(i), account)) return true;
        }
        return false;
    }

    /// @inheritdoc IHolderFeeHook
    function meets(uint256 index, address account) external view returns (bool) {
        return index < holdingCount && account != address(0) && _meets(holding(index), account);
    }

    /// @inheritdoc IHolderFeeHook
    function isTrustedRouter(address router) public view returns (bool) {
        return
            router != address(0) && (router == trustedRouter0 || router == trustedRouter1 || router == trustedRouter2);
    }

    /// @inheritdoc IHolderFeeHook
    function resolveSwapper(address sender) public view returns (address) {
        return isTrustedRouter(sender) ? _reportedSender(sender) : sender;
    }

    // ───────────────────────────── internals ─────────────────────────────

    function _meets(Holding memory h, address who) private view returns (bool) {
        if (_balance(h.token, who) >= h.minBalance) return true;
        return h.minBalance == 1 && _isBoundAccount(who, h.token);
    }

    /// @dev `balanceOf(who)` on `token`, 0 if the call reverts or returns fewer than 32 bytes.
    ///      Copies at most 32 bytes of return data, so a hostile token cannot return-bomb the swap.
    function _balance(address token, address who) private view returns (uint256 bal) {
        bytes4 selector = 0x70a08231; // balanceOf(address)
        assembly ("memory-safe") {
            mstore(0x00, selector)
            mstore(0x04, who)
            let ok := staticcall(LOOKUP_GAS, token, 0x00, 0x24, 0x00, 0x20)
            ok := and(ok, gt(returndatasize(), 31))
            if ok { bal := mload(0x00) }
        }
    }

    /// @dev The trusted router's `msgSender()`, or address(0) if the call fails or the word is not an address.
    function _reportedSender(address router) private view returns (address) {
        bytes4 selector = 0xd737d0c7; // msgSender()
        uint256 raw;
        bool ok;
        assembly ("memory-safe") {
            mstore(0x00, selector)
            ok := staticcall(LOOKUP_GAS, router, 0x00, 0x04, 0x00, 0x20)
            ok := and(ok, gt(returndatasize(), 31))
            if ok { raw := mload(0x00) }
        }
        if (!ok || raw >> 160 != 0) return address(0);
        return address(uint160(raw));
    }

    /// @dev True is: `account` is the ERC-6551 account the registry deploys, with the trusted implementation, for
    ///      a token id of `token` on this chain. Reads the footer of the account's own code and recomputes the
    ///      CREATE2 address; a match proves the registry deployed exactly that proxy.
    function _isBoundAccount(address account, address token) private view returns (bool) {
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
        if (chainId != block.chainid || rawToken != uint256(uint160(token))) return false;

        bytes32 codeHash = keccak256(
            abi.encodePacked(
                hex"3d60ad80600a3d3981f3363d3d373d3d3d363d73",
                accountImplementation,
                hex"5af43d82803e903d91602b57fd5bf3",
                abi.encode(salt, chainId, token, tokenId)
            )
        );
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), registry, salt, codeHash))))) == account;
    }
}
