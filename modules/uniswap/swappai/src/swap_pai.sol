// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.26;

import {Coin, IERC20} from "./base/coin.sol";

interface IWellSwap {
    function usdc() external view returns (address);
    function pai() external view returns (address);
    function deposit(uint256 usdcIn, address to) external returns (uint256 paiOut);
    function redeem(uint256 paiIn, address to) external returns (uint256 usdcOut);
}

/// @dev Uniswap v3 SwapRouter02. Its exactInput takes no deadline, so swapPAI checks one itself.
interface IV3SwapRouter {
    struct ExactInputParams {
        bytes path;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    function exactInput(ExactInputParams calldata params) external payable returns (uint256 amountOut);
}

interface IWETH9 {
    function deposit() external payable;
    function withdraw(uint256) external;
}

/// @title swapPAI: redeem PAI into another coin, or pay for PAI with another coin, in one transaction.
/// @notice It stands beside the CreditWell and leaves the peg alone: every PAI enters and leaves at exactly 1 USDC.
///         - redeemAs() is: PAI -> CreditWell.redeem (1:1) -> USDC -> Uniswap v3 -> the coin asked for.
///         - payWith() is: a coin -> Uniswap v3 -> USDC -> CreditWell.deposit (1:1) -> PAI.
///         The pool sets the price; there is no oracle. The caller names the least they accept. Below it the
///         whole transaction reverts and nothing moves.
///         The phi fee is 16.18% of this call's gas fee, in the chain's coin, paid to the Treasury (treasury.sol).
///         The caller sends at least that much; what the fee does not use returns in the same transaction.
///         No owner, no setter, no pause, no upgrade. It holds nothing between transactions.
/// @author Professor Codephreak
/// @custom:technical https://github.com/AgenticPlace/marketspace/blob/main/bridge/drawbridge/TECHNICAL.md (§8 the page, swapPAI)
/// @custom:deployments https://github.com/AgenticPlace/marketspace/blob/main/bridge/drawbridge/deployments/testnet.json
contract swapPAI {
    /// @notice PAI units (18 decimals) per USDC unit (6 decimals).
    uint256 public constant SCALE = 1e12;
    /// @notice The phi fee as a share of the gas fee: phi/10, 18 decimals.
    uint256 public constant PHI_FEE_WAD = 161803398874989485;
    /// @notice Gas added to the measured gas for the part of the transaction the call cannot measure itself.
    uint256 public constant FEE_OVERHEAD_GAS = 42_000;
    IWellSwap public immutable well;
    IERC20 public immutable pai;
    IERC20 public immutable usdc;
    IV3SwapRouter public immutable router;
    address public immutable weth;
    /// @notice Where every phi fee goes.
    address payable public immutable treasury;

    /// @dev Reentrancy lock: 1 free, 2 held.
    uint256 private locked = 1;

    event RedeemedAs(address indexed from, address indexed to, address indexed tokenOut, uint256 paiIn, uint256 usdcMid, uint256 amountOut);
    event PhiFee(address indexed payer, uint256 gasFee, uint256 fee);
    event PaidWith(address indexed from, address indexed to, address indexed tokenIn, uint256 amountIn, uint256 usdcMid, uint256 paiOut);

    constructor(address _well, address _router, address _weth, address payable _treasury) {
        require(_well != address(0) && _router != address(0) && _weth != address(0) && _treasury != address(0), "SWAP/zero");
        treasury = _treasury;
        well = IWellSwap(_well);
        pai = IERC20(well.pai());
        usdc = IERC20(well.usdc());
        require(address(usdc) != address(0), "SWAP/no-well-here");
        router = IV3SwapRouter(_router);
        weth = _weth;
    }

    modifier lock() {
        require(locked == 1, "SWAP/reentered");
        locked = 2;
        _;
        locked = 1;
    }

    modifier live(uint256 deadline) {
        require(block.timestamp <= deadline, "SWAP/late");
        _;
    }

    /// @dev Charge the phi fee on the gas used since `g0`. `budget` is the coin the caller sent for it.
    ///      The fee goes to the Treasury and the rest back to the caller. Reverts SWAP/fee if the budget is short.
    function _phiFee(uint256 g0, uint256 budget) private {
        uint256 gasFee = (g0 - gasleft() + FEE_OVERHEAD_GAS) * tx.gasprice;
        uint256 fee = gasFee * PHI_FEE_WAD / 1e18;
        require(budget >= fee, "SWAP/fee");
        if (fee > 0) Coin.send(treasury, fee);
        if (budget > fee) Coin.send(msg.sender, budget - fee);
        emit PhiFee(msg.sender, gasFee, fee);
    }

    /// @notice The phi fee for a call that uses `gasUsed` gas at `gasPrice`. Send at least this; the rest returns.
    function phiFee(uint256 gasUsed, uint256 gasPrice) external pure returns (uint256) {
        return (gasUsed + FEE_OVERHEAD_GAS) * gasPrice * PHI_FEE_WAD / 1e18;
    }

    receive() external payable {
        require(msg.sender == weth, "SWAP/only-weth"); // coin arrives only from unwrapping WETH
    }

    /// @notice Take `paiIn` PAI from the caller (needs an allowance), redeem it 1:1 for USDC, swap the USDC along
    ///         `path`, and send the result to `to`. msg.value is the budget for the phi fee.
    /// @param paiIn    PAI to redeem: a whole multiple of 1e12.
    /// @param path     A Uniswap v3 path (token, fee, token, ...) that starts with USDC.
    /// @param minOut   The least of the final coin the caller accepts.
    /// @param to       Who receives it.
    /// @param asEth    True is: receive the chain's coin. The path must end in WETH, which is unwrapped.
    /// @param deadline The latest block time at which this may run.
    function redeemAs(uint256 paiIn, bytes calldata path, uint256 minOut, address to, bool asEth, uint256 deadline)
        external
        payable
        lock
        live(deadline)
        returns (uint256 amountOut)
    {
        uint256 g0 = gasleft();
        require(to != address(0) && paiIn > 0 && paiIn % SCALE == 0, "SWAP/bad-args");
        require(_first(path) == address(usdc), "SWAP/path-start");
        address tokenOut = _last(path);
        require(tokenOut != address(usdc) && tokenOut != address(pai), "SWAP/path-end");
        require(!asEth || tokenOut == weth, "SWAP/not-weth");

        Coin.transferFrom(address(pai), msg.sender, address(this), paiIn);
        uint256 usdcMid = well.redeem(paiIn, address(this));
        Coin.approve(address(usdc), address(router), usdcMid);
        amountOut = router.exactInput(
            IV3SwapRouter.ExactInputParams({path: path, recipient: asEth ? address(this) : to, amountIn: usdcMid, amountOutMinimum: minOut})
        );
        require(amountOut >= minOut, "SWAP/min-out");
        require(usdc.allowance(address(this), address(router)) == 0, "SWAP/unspent"); // the router took all of it
        if (asEth) {
            IWETH9(weth).withdraw(amountOut);
            Coin.send(to, amountOut);
        }
        emit RedeemedAs(msg.sender, to, asEth ? address(0) : tokenOut, paiIn, usdcMid, amountOut);
        _phiFee(g0, msg.value);
    }

    /// @notice Swap `amountIn` of a coin along `path` into USDC and deposit all of it 1:1 for PAI, minted to `to`.
    /// @param path     A Uniswap v3 path that ends with USDC.
    /// @param amountIn How much of the first coin to spend. For a token the caller's allowance is used, and only
    ///                 what arrives is spent.
    /// @param minPai   The least PAI the caller accepts (18 decimals).
    /// @param to       Who receives the PAI.
    /// @param withEth  True is: pay in the chain's coin. The path starts with WETH, and msg.value is `amountIn`
    ///                 plus the budget for the phi fee. False is: msg.value is the fee budget alone.
    /// @param deadline The latest block time at which this may run.
    function payWith(bytes calldata path, uint256 amountIn, uint256 minPai, address to, bool withEth, uint256 deadline)
        external
        payable
        lock
        live(deadline)
        returns (uint256 paiOut)
    {
        uint256 g0 = gasleft();
        uint256 feeBudget = msg.value;
        require(to != address(0) && amountIn > 0, "SWAP/bad-args");
        require(_last(path) == address(usdc), "SWAP/path-end");
        address tokenIn = _first(path);
        require(tokenIn != address(usdc) && tokenIn != address(pai), "SWAP/path-start");
        if (withEth) {
            require(tokenIn == weth && msg.value >= amountIn, "SWAP/eth");
            feeBudget = msg.value - amountIn;
            IWETH9(weth).deposit{value: amountIn}();
        } else {
            uint256 before = IERC20(tokenIn).balanceOf(address(this));
            Coin.transferFrom(tokenIn, msg.sender, address(this), amountIn);
            amountIn = IERC20(tokenIn).balanceOf(address(this)) - before; // spend only what arrived
        }
        Coin.approve(tokenIn, address(router), amountIn);
        uint256 usdcMid = router.exactInput(
            IV3SwapRouter.ExactInputParams({path: path, recipient: address(this), amountIn: amountIn, amountOutMinimum: minPai / SCALE})
        );
        require(IERC20(tokenIn).allowance(address(this), address(router)) == 0, "SWAP/unspent");
        Coin.approve(address(usdc), address(well), usdcMid);
        paiOut = well.deposit(usdcMid, to);
        require(paiOut >= minPai, "SWAP/min-out");
        emit PaidWith(msg.sender, to, withEth ? address(0) : tokenIn, amountIn, usdcMid, paiOut);
        _phiFee(g0, feeBudget);
    }

    /// @dev A v3 path is token (20 bytes), then one or more of fee (3 bytes) and token (20 bytes).
    function _first(bytes calldata path) private pure returns (address a) {
        require(path.length >= 43 && (path.length - 20) % 23 == 0, "SWAP/path");
        a = address(bytes20(path[:20]));
    }

    function _last(bytes calldata path) private pure returns (address a) {
        require(path.length >= 43 && (path.length - 20) % 23 == 0, "SWAP/path");
        a = address(bytes20(path[path.length - 20:]));
    }
}
