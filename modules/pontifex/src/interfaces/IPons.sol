// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
interface IPons {
    error Pons_LimenExceeded();
    error Pons_NotPontifex();
    error Pons_ZeroValue();
    event CustodiaSet(address indexed custodia);
    event PontemLimenSet(uint256 mintingLimit, uint256 burningLimit, address indexed pontem);
    struct Pontem { Limen minterLimen; Limen burnerLimen; }
    struct Limen { uint256 timestamp; uint256 ratePerSecond; uint256 maxLimit; uint256 currentLimit; }
    function mint(address to, uint256 amount) external;
    function burn(address from, uint256 amount) external;
    function setCustodia(address custodia) external;
    function setLimens(address pontem, uint256 mintingLimit, uint256 burningLimit) external;
    function mintingMaxLimitOf(address pontem) external view returns (uint256);
    function burningMaxLimitOf(address pontem) external view returns (uint256);
    function mintingCurrentLimitOf(address pontem) external view returns (uint256);
    function burningCurrentLimitOf(address pontem) external view returns (uint256);
    function custodia() external view returns (address);
}
