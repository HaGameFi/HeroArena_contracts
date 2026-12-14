// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {HeroArenaProfileInterface} from "./interfaces/HeroArenaProfileInterface.sol";
import {TournamentDependencies} from "./libraries/TournamentDependencies.sol";

import "./HeroArenaTournamentV2.sol";

/**
 * @title HeroArenaTournamentDeployerV2
 */
contract HeroArenaTournamentDeployerV2 is Ownable {
    using SafeERC20 for IERC20;

    // ---------- External deps ----------
    /// @dev PaymentToken is set once in the constructor and never mutated;
    IERC20 public immutable PaymentToken;
    HeroArenaProfileInterface public immutable HeroArenaProfileSC;

    // display current WorldCup smart contract address
    address public currentTournamentAddress;

    // Monotonically increasing salt nonce so repeat deployments with the same
    // admin cannot collide / brick createTournament.
    uint256 public deployNonce;

    event AdminTokenRecovery(address indexed tokenRecovered, uint256 amount);
    event NewTournamentContract(address indexed tournamentAddress);

    constructor(IERC20 _PaymentToken, HeroArenaProfileInterface _HeroArenaProfileSC) Ownable(msg.sender) {
        require(address(_PaymentToken) != address(0), "PaymentToken cannot be zero");
        require(address(_HeroArenaProfileSC) != address(0), "Profile SC cannot be zero");
        TournamentDependencies.validate(address(_PaymentToken), address(_HeroArenaProfileSC));
        PaymentToken = _PaymentToken;
        HeroArenaProfileSC = _HeroArenaProfileSC;
    }

    /// @notice Deploy a tournament with a fixed registration cap. Rewards are handled externally.
    /// @param _maxRegisteredPlayers Maximum paid and free registrations; must be at least 2.
    function createTournament(address _adminAddress, uint256 _maxRegisteredPlayers)
        external
        onlyOwner
    {
        require(_adminAddress != address(0), "admin cannot be zero");
        require(_maxRegisteredPlayers > 1, "Registration limit must be 2 at least");

        bytes memory bytecode = type(HeroArenaTournamentV2).creationCode;
        // include deployNonce so the same params can be deployed more than
        // once and a salt collision can never silently return address(0).
        bytes32 salt =
            keccak256(abi.encodePacked(_adminAddress, _maxRegisteredPlayers, deployNonce));
        unchecked { ++deployNonce; }

        address touranmentAddress;
        assembly {
            touranmentAddress := create2(0, add(bytecode, 32), mload(bytecode), salt)
        }
        // create2 returns 0 on failure (e.g. salt collision); fail loudly
        // instead of calling initialize() on the zero address.
        require(touranmentAddress != address(0), "CREATE2 deployment failed");

        HeroArenaTournamentV2(touranmentAddress).initialize(_adminAddress, address(PaymentToken), address(HeroArenaProfileSC), _maxRegisteredPlayers);

        if (currentTournamentAddress != touranmentAddress) {
            currentTournamentAddress = touranmentAddress;
        }

        emit NewTournamentContract(touranmentAddress);
    }

    /**
     * @notice It allows the admin to recover wrong tokens sent to the contract
     * @param _tokenAddress: the address of the token to withdraw
     * @dev This function is only callable by admin.
     */
    function recoverWrongTokens(address _tokenAddress) external onlyOwner {
        uint256 balanceToRecover = IERC20(_tokenAddress).balanceOf(address(this));
        require(balanceToRecover > 0, "Operations: Balance must be > 0");
        IERC20(_tokenAddress).safeTransfer(address(msg.sender), balanceToRecover);

        emit AdminTokenRecovery(_tokenAddress, balanceToRecover);
    }
}
