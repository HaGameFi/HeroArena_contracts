// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {HeroArenaProfileInterface} from "../interfaces/HeroArenaProfileInterface.sol";

/// @dev Checks the read interfaces used by tournaments. This is not a token allowlist.
library TournamentDependencies {
    function validate(address hap, address profile) internal view {
        require(hap.code.length > 0, "HAP token must be a contract");
        require(profile.code.length > 0, "Profile must be a contract");

        (bool ok, bytes memory data) = hap.staticcall(
            abi.encodeCall(IERC20.balanceOf, (address(this)))
        );
        require(ok && data.length == 32, "Invalid HAP token interface");

        (ok, data) = profile.staticcall(
            abi.encodeCall(HeroArenaProfileInterface.hasRegistered, (address(this)))
        );
        require(
            ok && data.length == 32 && abi.decode(data, (uint256)) <= 1,
            "Invalid Profile interface"
        );
    }
}
