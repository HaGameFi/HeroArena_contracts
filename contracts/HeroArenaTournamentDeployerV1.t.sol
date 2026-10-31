// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";

import {HeroArenaTournamentDeployerV1} from "./HeroArenaTournamentDeployerV1.sol";
import {HeroArenaTournamentV1} from "./HeroArenaTournamentV1.sol";
import {HeroArenaProfileInterface} from "./interfaces/HeroArenaProfileInterface.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockHeroArenaProfile} from "./mocks/MockHeroArenaProfile.sol";

contract HeroArenaTournamentDeployerV1Test is Test {
    HeroArenaTournamentDeployerV1 deployer;
    MockERC20 hap;
    MockERC20 strayToken;
    MockHeroArenaProfile profile;

    address admin;
    address stranger;

    uint256 constant REG_FEE = 100e18;
    bytes32 constant LIQUIDATOR_ROLE = keccak256("LIQUIDATOR_ROLE");

    function setUp() public {
        admin    = makeAddr("admin");
        stranger = makeAddr("stranger");

        hap      = new MockERC20();
        strayToken = new MockERC20();
        profile  = new MockHeroArenaProfile();

        deployer = new HeroArenaTournamentDeployerV1(
            hap,
            REG_FEE,
            HeroArenaProfileInterface(address(profile))
        );
    }

    // ═════════════════════════════════════════════════════════════════════════
    // constructor
    // ═════════════════════════════════════════════════════════════════════════

    function test_CreateTournament_CustomCapAndRejectZero() public {
        vm.expectRevert("Registration limit must be 2 at least");
        deployer.createTournament(admin, 0);
        assertEq(deployer.deployNonce(), 0);
        deployer.createTournament(admin, 64);
        HeroArenaTournamentV1 wc = HeroArenaTournamentV1(deployer.currentWCAddress());
        assertEq(wc.maxRegisteredPlayers(), 64);
    }

    function test_Constructor_SetsDeps() public view {
        assertEq(address(deployer.HapToken()), address(hap));
        assertEq(deployer.registrationFee(), REG_FEE);
        assertEq(address(deployer.HeroArenaProfileSC()), address(profile));
        assertEq(deployer.owner(), address(this));
    }

    function test_Constructor_RejectsZeroHap() public {
        vm.expectRevert("HapToken cannot be zero");
        new HeroArenaTournamentDeployerV1(MockERC20(address(0)), REG_FEE, HeroArenaProfileInterface(address(profile)));
    }

    function test_Constructor_RejectsZeroProfile() public {
        vm.expectRevert("Profile SC cannot be zero");
        new HeroArenaTournamentDeployerV1(hap, REG_FEE, HeroArenaProfileInterface(address(0)));
    }

    // ═════════════════════════════════════════════════════════════════════════
    // createTournament — happy path & dependency forwarding (C-1)
    // ═════════════════════════════════════════════════════════════════════════

    function test_CreateTournament_DeploysAndInitializes() public {
        deployer.createTournament(admin, 128);
        address wcAddr = deployer.currentWCAddress();
        assertTrue(wcAddr != address(0));

        HeroArenaTournamentV1 wc = HeroArenaTournamentV1(payable(wcAddr));
        // C-1: deps are forwarded into the deployed contract
        assertEq(address(wc.HapToken()), address(hap));
        assertEq(wc.registrationFee(), REG_FEE);
        assertEq(wc.maxRegisteredPlayers(), 128);
        assertEq(address(wc.HeroArenaProfileSC()), address(profile));
        // Admin owns it and manages roles, but receives no settlement role.
        assertEq(wc.owner(), admin);
        assertTrue(wc.hasRole(wc.DEFAULT_ADMIN_ROLE(), admin));
        assertFalse(wc.hasRole(LIQUIDATOR_ROLE, admin));
    }

    function test_CreateTournament_OnlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        deployer.createTournament(admin, 128);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // H-2: admin zero-address guard
    // ═════════════════════════════════════════════════════════════════════════

    function test_CreateTournament_RejectsZeroAdmin() public {
        vm.expectRevert("admin cannot be zero");
        deployer.createTournament(address(0), 128);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // H-1: nonce-based salt lets identical params deploy twice without collision
    // ═════════════════════════════════════════════════════════════════════════

    function test_CreateTournament_SameParamsTwiceProducesDistinctContracts() public {
        deployer.createTournament(admin, 128);
        address first = deployer.currentWCAddress();

        // identical params — would collide under a nonce-less salt
        deployer.createTournament(admin, 128);
        address second = deployer.currentWCAddress();

        assertTrue(first != address(0) && second != address(0));
        assertTrue(first != second, "H-1: distinct addresses via deployNonce");
        assertEq(deployer.deployNonce(), 2);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // recoverWrongTokens
    // ═════════════════════════════════════════════════════════════════════════

    function test_RecoverWrongTokens() public {
        strayToken.mint(address(deployer), 7e18);
        uint256 before = strayToken.balanceOf(address(this));
        deployer.recoverWrongTokens(address(strayToken));
        assertEq(strayToken.balanceOf(address(this)) - before, 7e18);
    }

    function test_RecoverWrongTokens_RevertsOnZeroBalance() public {
        vm.expectRevert("Operations: Balance must be > 0");
        deployer.recoverWrongTokens(address(strayToken));
    }

    function test_RecoverWrongTokens_OnlyOwner() public {
        strayToken.mint(address(deployer), 1e18);
        vm.prank(stranger);
        vm.expectRevert();
        deployer.recoverWrongTokens(address(strayToken));
    }
}
