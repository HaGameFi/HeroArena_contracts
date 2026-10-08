// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {HeroArenaChallenges} from "./HeroArenaChallenges.sol";
import {HeroArenaMeetTheDwarves} from "./HeroArenaMeetTheDwarves.sol";
import {HeroArenaProfile} from "./HeroArenaProfile.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract HeroArenaMeetTheDwarvesTest is Test {
    HeroArenaChallenges challenges;
    HeroArenaMeetTheDwarves dwarves;
    HeroArenaProfile profile;

    address operator = makeAddr("operator");
    address user = makeAddr("user");
    address stranger = makeAddr("stranger");

    bytes32 constant OPERATOR_ROLE = keccak256("OPERATOR_ROLE");
    bytes32 constant CHALLENGE_ADMIN_ROLE = keccak256("CHALLENGE_ADMIN_ROLE");

    function setUp() public {
        MockERC20 hapToken = new MockERC20();
        profile = new HeroArenaProfile(IERC20(address(hapToken)), 0, 0);
        challenges = new HeroArenaChallenges();
        dwarves = new HeroArenaMeetTheDwarves(challenges, profile);

        challenges.grantRole(CHALLENGE_ADMIN_ROLE, address(dwarves));
        dwarves.initLevels();
        profile.grantRole(profile.POINT_ROLE(), address(dwarves));
        dwarves.grantRole(OPERATOR_ROLE, operator);
        dwarves.updateAvailableSubmit(true);

        profile.addTeam("Dwarves", "Dwarves team");
        vm.prank(user);
        profile.createProfile(1, type(uint256).max);
    }

    function test_ConstructorAndInitialization() public view {
        assertEq(address(dwarves.HeroArenaChallengesSC()), address(challenges));
        assertEq(address(dwarves.HeroArenaProfileSC()), address(profile));
        assertEq(dwarves.owner(), address(this));
        assertTrue(dwarves.hasRole(dwarves.DEFAULT_ADMIN_ROLE(), address(this)));
        assertEq(dwarves.submitMinLevelId(), 15);
        assertEq(dwarves.submitMaxLevelId(), 21);
    }

    function test_InitLevelsSetsNamesAndRewards() public view {
        uint8[] memory ids = new uint8[](7);
        for (uint8 i; i < 7; ++i) ids[i] = i + 15;
        (string[] memory names, uint256[] memory points) = challenges.getLevelNameAndPointsBatch(ids);
        assertEq(names[0], "Suprise Attack"); assertEq(points[0], 10);
        assertEq(names[1], "Pick Me, Pick Me!"); assertEq(points[1], 15);
        assertEq(names[2], "Weakend Foes"); assertEq(points[2], 15);
        assertEq(names[3], "OutNumbered"); assertEq(points[3], 20);
        assertEq(names[4], "Team Effort"); assertEq(points[4], 20);
        assertEq(names[5], "ShotGun Fun"); assertEq(points[5], 15);
        assertEq(names[6], "Decisions"); assertEq(points[6], 25);
    }

    function test_InitLevelsCannotRunTwiceOrByStranger() public {
        vm.expectRevert("Already initialized");
        dwarves.initLevels();
        vm.prank(stranger);
        vm.expectRevert();
        dwarves.initLevels();
    }

    function test_SubmitUpdatesChallengeAndProfile() public {
        vm.expectEmit(true, true, true, true);
        emit HeroArenaMeetTheDwarves.LevelSubmited(user, 1, 15, 10);
        vm.prank(operator);
        dwarves.submitLv(user, 15);

        assertEq(challenges.lvCount(15), 1);
        assertTrue(challenges.getSubmitStatus(user, 15));
        (, uint256 points,,,) = profile.getUserProfile(user);
        assertEq(points, 10);
    }

    function test_SubmitAllValidLevels() public {
        for (uint8 level = 15; level <= 21; ++level) {
            vm.prank(operator);
            dwarves.submitLv(user, level);
            assertTrue(challenges.getSubmitStatus(user, level));
        }
        (, uint256 points,,,) = profile.getUserProfile(user);
        assertEq(points, 120);
    }

    function test_SubmitRejectsDisabledInvalidDuplicateAndUnauthorized() public {
        dwarves.updateAvailableSubmit(false);
        vm.prank(operator);
        vm.expectRevert("Cannot submit");
        dwarves.submitLv(user, 15);

        dwarves.updateAvailableSubmit(true);
        vm.prank(operator);
        vm.expectRevert("Input levelId unavailable");
        dwarves.submitLv(user, 14);
        vm.prank(operator);
        vm.expectRevert("Input levelId unavailable");
        dwarves.submitLv(user, 22);

        vm.prank(operator);
        dwarves.submitLv(user, 15);
        vm.prank(operator);
        vm.expectRevert("User can only submit once");
        dwarves.submitLv(user, 15);

        vm.prank(stranger);
        vm.expectRevert("Not an operator role");
        dwarves.submitLv(user, 16);
    }

    function test_OwnershipTransferSynchronizesAdminRole() public {
        bytes32 adminRole = dwarves.DEFAULT_ADMIN_ROLE();
        dwarves.transferOwnership(stranger);
        assertTrue(dwarves.hasRole(adminRole, stranger));
        assertFalse(dwarves.hasRole(adminRole, address(this)));
        vm.prank(stranger);
        dwarves.revokeRole(OPERATOR_ROLE, operator);
        assertFalse(dwarves.hasRole(OPERATOR_ROLE, operator));
    }

    function test_ConstructorRejectsZeroAddresses() public {
        vm.expectRevert("Challenges cannot be zero");
        new HeroArenaMeetTheDwarves(HeroArenaChallenges(address(0)), profile);
        vm.expectRevert("Profile cannot be zero");
        new HeroArenaMeetTheDwarves(challenges, HeroArenaProfile(address(0)));
    }
}
