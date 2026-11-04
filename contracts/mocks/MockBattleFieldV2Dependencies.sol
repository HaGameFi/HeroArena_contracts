// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721Enumerable} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721Enumerable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {MockERC20} from "./MockERC20.sol";

/// @dev Deliberately exposes only the legacy ownership queries, without hasBattleField.
contract MockLegacyBattleFields is ERC721Enumerable, Ownable {
    uint256 private nextId;
    mapping(uint256 => uint8) private ids;

    constructor() ERC721("Legacy BattleFields", "LBF") Ownable(msg.sender) {}

    function mint(address to, uint8 id) external onlyOwner returns (uint256 tokenId) {
        tokenId = ++nextId;
        ids[tokenId] = id;
        _mint(to, tokenId);
    }

    function getTokensByOwner(address user) external view returns (uint256[] memory tokens) {
        tokens = new uint256[](balanceOf(user));
        for (uint256 i; i < tokens.length; ++i) tokens[i] = tokenOfOwnerByIndex(user, i);
    }

    function getBattleFieldIdBatch(uint256[] calldata tokens) external view returns (uint8[] memory result) {
        result = new uint8[](tokens.length);
        for (uint256 i; i < tokens.length; ++i) result[i] = ids[tokens[i]];
    }
}

interface IBattleFieldV2Mint {
    function mintNFT(uint8 id) external;
}

/// @dev Acts as both payment token and buyer, reentering before the outer mint.
contract MockBattleFieldReentrantToken is MockERC20 {
    bool private attacking;
    bool public reentrySucceeded;
    address private target;

    function attack(address mining) external {
        target = mining;
        _mint(address(this), 1_000 ether);
        _approve(address(this), mining, type(uint256).max);
        attacking = true;
        IBattleFieldV2Mint(mining).mintNFT(2);
        attacking = false;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (attacking) {
            attacking = false;
            (reentrySucceeded,) = target.call(abi.encodeCall(IBattleFieldV2Mint.mintNFT, (2)));
        }
        return super.transferFrom(from, to, amount);
    }
}
