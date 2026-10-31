// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {MockERC20} from "./MockERC20.sol";

/// @dev Test token that rejects transfers to one chosen refund recipient.
contract MockRefundERC20 is MockERC20 {
    address public blockedRecipient;

    function setBlockedRecipient(address recipient) external {
        blockedRecipient = recipient;
    }

    function _update(address from, address to, uint256 amount) internal override {
        require(to == address(0) || to != blockedRecipient, "Refund blocked");
        super._update(from, to, amount);
    }
}
