// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev A configurable-decimals mintable mock (USDC-shaped).
contract MockStable is ERC20 {
    uint8 private immutable _dec;

    constructor(string memory n, string memory s, uint8 d) ERC20(n, s) {
        _dec = d;
    }

    function decimals() public view override returns (uint8) {
        return _dec;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev A token that burns a fixed bps on every transfer — the fee-on-transfer case the lockbox
///      and `sendCanonical` defend against (F1: credit the delta, never the requested amount).
contract MockFeeOnTransfer is ERC20 {
    uint256 public immutable feeBps;

    constructor(uint256 feeBps_) ERC20("FeeOnTransfer", "FOT") {
        feeBps = feeBps_;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function _update(address from, address to, uint256 value) internal override {
        if (from == address(0) || to == address(0) || feeBps == 0) {
            super._update(from, to, value);
            return;
        }
        uint256 fee = (value * feeBps) / 10_000;
        super._update(from, address(0xdead), fee); // burn to a sink
        super._update(from, to, value - fee);
    }
}

/// @dev The SCIEN·TIFIC shape: a zero-import, FIXED-supply ERC-20 — the entire 2^256-1 supply is
///      minted to the deployer at genesis; there is no mint, no burn, no bridge role. Bridging it is
///      therefore lock (canonical chain) → xERC20 burn/mint (everywhere else). Used by the e2e proof
///      as the "canonical" asset on chain A.
contract MockCanonical {
    string public constant name = "Mock Canonical";
    string public constant symbol = "CANON";
    uint8 public constant decimals = 18;
    uint256 public constant TOTAL_SUPPLY = type(uint256).max;
    uint256 public immutable totalSupply = TOTAL_SUPPLY;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(address genesisHolder) {
        balanceOf[genesisHolder] = TOTAL_SUPPLY;
        emit Transfer(address(0), genesisHolder, TOTAL_SUPPLY);
    }

    function transfer(address to, uint256 value) external returns (bool) {
        _move(msg.sender, to, value);
        return true;
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        uint256 a = allowance[from][msg.sender];
        if (a != type(uint256).max) {
            require(a >= value, "CANON: allowance");
            allowance[from][msg.sender] = a - value;
        }
        _move(from, to, value);
        return true;
    }

    function _move(address from, address to, uint256 value) internal {
        require(to != address(0), "CANON: zero to");
        uint256 b = balanceOf[from];
        require(b >= value, "CANON: balance");
        unchecked {
            balanceOf[from] = b - value;
        }
        balanceOf[to] += value;
        emit Transfer(from, to, value);
    }
}

/// @dev The wAR shape: wARbridge's WrappedToken is a 12-decimal ERC-20 (AR has 12 decimals — winston)
///      whose mint/burn are gated to the bridge. For the SPINBRIDGE anvil demo we only need a 12-dec
///      canonical that a lockbox can hold, so this is a plain mintable 12-dec token with a genesis
///      holder. Real wAR is minted only by the watchmen quorum.
contract MockWar is ERC20 {
    constructor(address genesisHolder) ERC20("Wrapped AR (mock)", "wAR") {
        _mint(genesisHolder, 1_000_000 * 10 ** 12);
    }

    function decimals() public pure override returns (uint8) {
        return 12;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
