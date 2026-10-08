// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {HeroArenaChallenges} from "./HeroArenaChallenges.sol";
import {HeroArenaMeetTheTribe} from "./HeroArenaMeetTheTribe.sol";
import {HeroArenaProfile} from "./HeroArenaProfile.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract HeroArenaMeetTheTribeTest is Test {
    HeroArenaChallenges challenges;
    HeroArenaMeetTheTribe tribe;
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
        tribe = new HeroArenaMeetTheTribe(challenges, profile);

        challenges.grantRole(CHALLENGE_ADMIN_ROLE, address(tribe));
        tribe.initLevels();
        profile.grantRole(profile.POINT_ROLE(), address(tribe));
        tribe.grantRole(OPERATOR_ROLE, operator);
        tribe.updateAvailableSubmit(true);

        profile.addTeam("Tribe Team", "Tribe team");
        vm.prank(user);
        profile.createProfile(1, type(uint256).max);
    }

    function test_ConstructorAndInitialization() public view {
        assertEq(address(tribe.HeroArenaChallengesSC()), address(challenges));
        assertEq(address(tribe.HeroArenaProfileSC()), address(profile));
        assertEq(tribe.owner(), address(this));
        assertTrue(tribe.hasRole(tribe.DEFAULT_ADMIN_ROLE(), address(this)));
        assertEq(tribe.submitMinLevelId(), 22);
        assertEq(tribe.submitMaxLevelId(), 28);
    }

    function test_InitLevelsSetsNamesAndRewards() public view {
        uint8[] memory ids = new uint8[](7);
        for (uint8 i; i < 7; ++i) ids[i] = i + 22;
        (string[] memory names, uint256[] memory points) = challenges.getLevelNameAndPointsBatch(ids);
        assertEq(names[0], "He Stands Alone"); assertEq(points[0], 10);
        assertEq(names[1], "Pain Train"); assertEq(points[1], 10);
        assertEq(names[2], "Dwarf Go Boom"); assertEq(points[2], 10);
        assertEq(names[3], "Clear A Path"); assertEq(points[3], 25);
        assertEq(names[4], "Options Galore"); assertEq(points[4], 20);
        assertEq(names[5], "Think Carefully"); assertEq(points[5], 15);
        assertEq(names[6], "Warrior Time"); assertEq(points[6], 25);
    }

    function test_InitLevelsCannotRunTwiceOrByStranger() public {
        vm.expectRevert("Already initialized");
        tribe.initLevels();
        vm.prank(stranger);
        vm.expectRevert();
        tribe.initLevels();
    }

    function test_SubmitUpdatesChallengeAndProfile() public {
        vm.expectEmit(true, true, true, true);
        emit HeroArenaMeetTheTribe.LevelSubmited(user, 1, 22, 10);
        vm.prank(operator);
        tribe.submitLv(user, 22);

        assertEq(challenges.lvCount(22), 1);
        assertTrue(challenges.getSubmitStatus(user, 22));
        (, uint256 points,,,) = profile.getUserProfile(user);
        assertEq(points, 10);
    }

    function test_SubmitAllValidLevels() public {
        for (uint8 level = 22; level <= 28; ++level) {
            vm.prank(operator);
            tribe.submitLv(user, level);
            assertTrue(challenges.getSubmitStatus(user, level));
        }
        (, uint256 points,,,) = profile.getUserProfile(user);
        assertEq(points, 115);
    }

    function test_SubmitRejectsDisabledInvalidDuplicateAndUnauthorized() public {
        tribe.updateAvailableSubmit(false);
        vm.prank(operator);
        vm.expectRevert("Cannot submit");
        tribe.submitLv(user, 22);

        tribe.updateAvailableSubmit(true);
        vm.prank(operator);
        vm.expectRevert("Input levelId unavailable");
        tribe.submitLv(user, 21);
        vm.prank(operator);
        vm.expectRevert("Input levelId unavailable");
        tribe.submitLv(user, 29);

        vm.prank(operator);
        tribe.submitLv(user, 22);
        vm.prank(operator);
        vm.expectRevert("User can only submit once");
        tribe.submitLv(user, 22);

        vm.prank(stranger);
        vm.expectRevert("Not an operator role");
        tribe.submitLv(user, 23);
    }

    function test_OwnershipTransferSynchronizesAdminRole() public {
        bytes32 adminRole = tribe.DEFAULT_ADMIN_ROLE();
        tribe.transferOwnership(stranger);
        assertTrue(tribe.hasRole(adminRole, stranger));
        assertFalse(tribe.hasRole(adminRole, address(this)));
        vm.prank(stranger);
        tribe.revokeRole(OPERATOR_ROLE, operator);
        assertFalse(tribe.hasRole(OPERATOR_ROLE, operator));
    }

    function test_ConstructorRejectsZeroAddresses() public {
        vm.expectRevert("Challenges cannot be zero");
        new HeroArenaMeetTheTribe(HeroArenaChallenges(address(0)), profile);
        vm.expectRevert("Profile cannot be zero");
        new HeroArenaMeetTheTribe(challenges, HeroArenaProfile(address(0)));
    }
}
