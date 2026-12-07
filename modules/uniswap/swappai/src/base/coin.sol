// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.26;

/// @notice The four ERC-20 calls the bridge makes on a token it did not write (USDC, WETH, an HTS token's facade).
interface IERC20 {
    function balanceOf(address a) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

/// @title Coin: sends the chain's coin and moves ERC-20 tokens. Every failure is a revert. No imports.
/// @notice - send() is a call with value and no data. All remaining gas is forwarded, so the receiver may be a
///           contract that counts what it receives (the Treasury, the Troll).
///         - transfer(), transferFrom() and approve() succeed only if the call did not revert, the token has code,
///           and it returned nothing (as USDT does) or true.
/// @author Professor Codephreak
library Coin {
    error CoinNotSent(address to, uint256 amount);
    error TokenCallFailed(address token);

    function send(address to, uint256 amount) internal {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert CoinNotSent(to, amount);
    }

    function transfer(address token, address to, uint256 amount) internal {
        _call(token, abi.encodeCall(IERC20.transfer, (to, amount)));
    }

    function transferFrom(address token, address from, address to, uint256 amount) internal {
        _call(token, abi.encodeCall(IERC20.transferFrom, (from, to, amount)));
    }

    function approve(address token, address spender, uint256 amount) internal {
        _call(token, abi.encodeCall(IERC20.approve, (spender, amount)));
    }

    function _call(address token, bytes memory data) private {
        (bool ok, bytes memory ret) = token.call(data);
        bool answered = ret.length == 0 ? token.code.length != 0 : (ret.length == 32 && abi.decode(ret, (bool)));
        if (!ok || !answered) revert TokenCallFailed(token);
    }
}
