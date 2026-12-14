// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {HeroArenaTournamentV2} from "./HeroArenaTournamentV2.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockRefundERC20} from "./mocks/MockRefundERC20.sol";
import {MockHeroArenaProfile} from "./mocks/MockHeroArenaProfile.sol";

contract HeroArenaTournamentV2Test is Test {
    HeroArenaTournamentV2 t;
    MockERC20 token;
    MockHeroArenaProfile profile;
    address alice; address bob; address carol; address liquidator; address stranger;
    bytes32 constant LIQUIDATOR_ROLE = keccak256("LIQUIDATOR_ROLE");
    uint256 constant FEE = 100 ether;

    function setUp() public {
        alice = makeAddr("alice"); bob = makeAddr("bob"); carol = makeAddr("carol");
        liquidator = makeAddr("liquidator"); stranger = makeAddr("stranger");
        token = new MockERC20(); profile = new MockHeroArenaProfile(); t = new HeroArenaTournamentV2();
        t.initialize(address(this), address(token), address(profile), 128);
        t.updateRegistrationFee(FEE); t.grantRole(LIQUIDATOR_ROLE, liquidator);
    }

    function _open() internal { t.setRegisterDeadline(block.timestamp + 1 days); }
    function _register(address player) internal {
        profile.setRegistered(player, true); token.mint(player, FEE);
        vm.startPrank(player); token.approve(address(t), FEE); t.registerTournament(FEE); vm.stopPrank();
    }
    function _registerFree(address player) internal { profile.setRegistered(player, true); }
    function _battle(address a, address b) internal {
        vm.warp(t.registerDeadline()); vm.prank(liquidator); t.createBattle(a, b);
    }

    function test_Initialize_SetsDependenciesAndRoles_AndRejectsSecondCall() public {
        assertEq(t.owner(), address(this)); assertEq(address(t.PaymentToken()), address(token));
        assertEq(address(t.HeroArenaProfileSC()), address(profile)); assertFalse(t.hasRole(LIQUIDATOR_ROLE, address(this)));
        vm.expectRevert(HeroArenaTournamentV2.AlreadyInitialized.selector);
        t.initialize(address(this), address(token), address(profile), 128);
    }

    function test_Registration_RequiresOpenProfileAndFeeBound() public {
        _registerFree(alice);
        vm.prank(alice); vm.expectRevert("Registration is closed"); t.registerTournament(FEE);
        _open(); vm.prank(alice); vm.expectRevert("Fee exceeds maximum"); t.registerTournament(FEE - 1);
        _register(alice); assertEq(t.registeredPlayerCount(), 1); assertEq(t.paidFee(alice), FEE);
        vm.prank(alice); vm.expectRevert("Already registered"); t.registerTournament(FEE);
    }

    function test_OwnerBatchRegistrationSkipsDuplicatesAndZeroAndChecksProfile() public {
        _open(); _registerFree(alice);
        address[] memory batch = new address[](3); batch[0] = address(0); batch[1] = alice; batch[2] = bob;
        vm.expectRevert("Profile not registered"); t.addRegisterPlayerAddresses(batch);
        _registerFree(bob); t.addRegisterPlayerAddresses(batch);
        assertEq(t.registeredPlayerCount(), 2); assertEq(t.paidFee(alice), 0);
    }

    function test_RefundsAreProcessedInBatchesThenResumeEnablesBattles() public {
        _open(); _register(alice); _register(bob); _register(carol);
        t.startRefundAll(); assertEq(t.refundPlayerCount(), 3);
        vm.expectRevert("Invalid batch size"); t.processRefunds(0);
        t.processRefunds(1); assertEq(t.refundCursor(), 1); assertEq(t.registeredPlayerCount(), 2);
        vm.expectRevert("Initial refunds incomplete"); t.resumeAllBattles();
        t.processRefunds(100); assertEq(t.registeredPlayerCount(), 0);
        // No eligible players remain after full refunds.
        vm.expectRevert("Not enough remaining players"); t.resumeAllBattles();
    }

    function test_RefundFailureCanRetryAndRemainingPlayersCanResume() public {
        MockRefundERC20 refundToken = new MockRefundERC20();
        HeroArenaTournamentV2 r = new HeroArenaTournamentV2();
        r.initialize(address(this), address(refundToken), address(profile), 8); r.updateRegistrationFee(FEE);
        r.grantRole(LIQUIDATOR_ROLE, liquidator); r.setRegisterDeadline(block.timestamp + 1 days);
        address[] memory players = new address[](3); players[0] = alice; players[1] = bob; players[2] = carol;
        for (uint256 i; i < players.length; ++i) {
            profile.setRegistered(players[i], true); refundToken.mint(players[i], FEE);
            vm.startPrank(players[i]); refundToken.approve(address(r), FEE); r.registerTournament(FEE); vm.stopPrank();
        }
        refundToken.setBlockedRecipient(alice); r.startRefundAll(); r.processRefunds(100);
        assertEq(r.failedRefundCount(), 1); assertEq(r.registeredPlayerCount(), 1);
        vm.expectRevert("Not enough remaining players"); r.resumeAllBattles();
        refundToken.setBlockedRecipient(bob); address[] memory retry = new address[](1); retry[0] = alice;
        r.retryFailedRefunds(retry); assertEq(r.failedRefundCount(), 2); assertEq(r.registeredPlayerCount(), 2);
        r.resumeAllBattles(); vm.prank(liquidator); r.createBattle(alice, bob);
        vm.expectRevert("Some players have no battle"); r.stopCreateBattle();
        vm.prank(liquidator); r.createBattle(alice, carol); r.stopCreateBattle();
        assertTrue(r.battleCreationStopped());
    }

    function test_ResumeThenBattleAndStopRequireAllPlayersSeated() public {
        MockRefundERC20 refundToken = new MockRefundERC20();
        HeroArenaTournamentV2 r = new HeroArenaTournamentV2();
        r.initialize(address(this), address(refundToken), address(profile), 8);
        r.updateRegistrationFee(FEE); r.grantRole(LIQUIDATOR_ROLE, liquidator);
        r.setRegisterDeadline(block.timestamp + 1 days);
        address[3] memory players = [alice, bob, carol];
        for (uint256 i; i < players.length; ++i) {
            profile.setRegistered(players[i], true); refundToken.mint(players[i], FEE);
            vm.startPrank(players[i]); refundToken.approve(address(r), FEE); r.registerTournament(FEE); vm.stopPrank();
        }
        refundToken.setBlockedRecipient(alice); r.startRefundAll(); r.processRefunds(100);
        assertEq(r.failedRefundCount(), 1); assertEq(r.registeredPlayerCount(), 1);
        refundToken.setBlockedRecipient(bob);
        address[] memory retry = new address[](1); retry[0] = alice; r.retryFailedRefunds(retry);
        assertEq(r.failedRefundCount(), 2); assertEq(r.registeredPlayerCount(), 2);
        r.resumeAllBattles();
        vm.prank(liquidator); r.createBattle(alice, bob);
        vm.expectRevert("Some players have no battle"); r.stopCreateBattle();
        vm.prank(liquidator); r.createBattle(alice, carol);
        r.stopCreateBattle();
        assertTrue(r.battleCreationStopped());
    }

    function test_BattleLifecycle_RequiresDeadlineAndLiquidatorAndPairIsUnique() public {
        _open(); _register(alice); _register(bob);
        vm.prank(liquidator); vm.expectRevert("Registration deadline not reached"); t.createBattle(alice, bob);
        vm.warp(t.registerDeadline()); vm.prank(stranger); vm.expectRevert(); t.createBattle(alice, bob);
        vm.prank(liquidator); t.createBattle(alice, bob);
        assertEq(t.getBattleCount(), 1); assertEq(t.participatedPlayerCount(), 2);
        vm.prank(liquidator); vm.expectRevert("Player pair already exists"); t.createBattle(bob, alice);
        vm.prank(liquidator); t.settleBattle(1, alice);
        assertEq(t.settledBattleCount(), 1);
    }

    function test_TransferOwnershipSynchronizesAdminRole() public {
        t.transferOwnership(bob); assertTrue(t.hasRole(t.DEFAULT_ADMIN_ROLE(), bob));
        assertFalse(t.hasRole(t.DEFAULT_ADMIN_ROLE(), address(this)));
    }
}
