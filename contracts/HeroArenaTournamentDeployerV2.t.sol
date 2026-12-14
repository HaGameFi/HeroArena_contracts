// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {HeroArenaTournamentDeployerV2} from "./HeroArenaTournamentDeployerV2.sol";
import {HeroArenaTournamentV2} from "./HeroArenaTournamentV2.sol";
import {HeroArenaProfileInterface} from "./interfaces/HeroArenaProfileInterface.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockHeroArenaProfile} from "./mocks/MockHeroArenaProfile.sol";

contract HeroArenaTournamentDeployerV2Test is Test {
    HeroArenaTournamentDeployerV2 deployer;
    MockERC20 token;
    MockERC20 stray;
    MockHeroArenaProfile profile;
    address admin;
    address stranger;
    bytes32 constant LIQUIDATOR_ROLE = keccak256("LIQUIDATOR_ROLE");

    function setUp() public {
        token = new MockERC20();
        stray = new MockERC20();
        profile = new MockHeroArenaProfile();
        admin = makeAddr("admin");
        stranger = makeAddr("stranger");
        deployer = new HeroArenaTournamentDeployerV2(token, HeroArenaProfileInterface(address(profile)));
    }

    function test_Constructor_SetsDependenciesAndOwner() public view {
        assertEq(address(deployer.PaymentToken()), address(token));
        assertEq(address(deployer.HeroArenaProfileSC()), address(profile));
        assertEq(deployer.owner(), address(this));
    }

    function test_Constructor_RejectsZeroDependencies() public {
        vm.expectRevert("PaymentToken cannot be zero");
        new HeroArenaTournamentDeployerV2(MockERC20(address(0)), HeroArenaProfileInterface(address(profile)));
        vm.expectRevert("Profile SC cannot be zero");
        new HeroArenaTournamentDeployerV2(token, HeroArenaProfileInterface(address(0)));
    }

    function test_CreateTournament_InitializesAndEmits() public {
        deployer.createTournament(admin, 64);
        HeroArenaTournamentV2 t = HeroArenaTournamentV2(deployer.currentTournamentAddress());
        assertEq(address(t.PaymentToken()), address(token));
        assertEq(address(t.HeroArenaProfileSC()), address(profile));
        assertEq(t.maxRegisteredPlayers(), 64);
        assertEq(t.owner(), admin);
        assertTrue(t.hasRole(t.DEFAULT_ADMIN_ROLE(), admin));
        assertFalse(t.hasRole(LIQUIDATOR_ROLE, admin));
        assertEq(deployer.deployNonce(), 1);
    }

    function test_CreateTournament_ValidatesInputsAndOwner() public {
        vm.expectRevert("admin cannot be zero"); deployer.createTournament(address(0), 8);
        vm.expectRevert("Registration limit must be 2 at least"); deployer.createTournament(admin, 1);
        vm.prank(stranger); vm.expectRevert(); deployer.createTournament(admin, 8);
        assertEq(deployer.deployNonce(), 0);
    }

    function test_CreateTournament_SameParametersProduceUniqueInstances() public {
        deployer.createTournament(admin, 8);
        address first = deployer.currentTournamentAddress();
        deployer.createTournament(admin, 8);
        assertTrue(first != deployer.currentTournamentAddress());
        assertEq(deployer.deployNonce(), 2);
    }

    function test_RecoverWrongTokens_OnlyOwnerAndRequiresBalance() public {
        vm.expectRevert("Operations: Balance must be > 0"); deployer.recoverWrongTokens(address(stray));
        stray.mint(address(deployer), 55);
        vm.prank(stranger); vm.expectRevert(); deployer.recoverWrongTokens(address(stray));
        vm.expectEmit(true, false, false, true);
        emit HeroArenaTournamentDeployerV2.AdminTokenRecovery(address(stray), 55);
        deployer.recoverWrongTokens(address(stray));
        assertEq(stray.balanceOf(address(this)), 55);
    }
}
