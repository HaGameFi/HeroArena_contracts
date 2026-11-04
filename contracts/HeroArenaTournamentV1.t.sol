// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";

import {HeroArenaTournamentV1} from "./HeroArenaTournamentV1.sol";
import {MockRefundERC20} from "./mocks/MockRefundERC20.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockHeroArenaProfile} from "./mocks/MockHeroArenaProfile.sol";

contract HeroArenaTournamentV1Test is Test {
    HeroArenaTournamentV1 wc;
    MockERC20 hap;
    MockERC20 strayToken;
    MockHeroArenaProfile profile;

    address admin;          // owner + DEFAULT_ADMIN_ROLE
    address liquidator;
    address alice;
    address bob;
    address carol;
    address stranger;

    bytes32 constant LIQUIDATOR_ROLE = keccak256("LIQUIDATOR_ROLE");
    uint256 constant REG_FEE = 100e18;

    function setUp() public {
        admin    = address(this);
        alice    = makeAddr("alice");
        bob      = makeAddr("bob");
        carol    = makeAddr("carol");
        stranger = makeAddr("stranger");
        liquidator = makeAddr("liquidator");

        hap      = new MockERC20();
        strayToken = new MockERC20();
        profile  = new MockHeroArenaProfile();

        wc = new HeroArenaTournamentV1();
        // Explicitly authorize a separate settlement account.
        wc.initialize(admin, address(hap), address(profile), 128);
        wc.updateRegistrationFee(REG_FEE);
        wc.grantRole(LIQUIDATOR_ROLE, liquidator);
    }

    // ─── helpers ────────────────────────────────────────────────────────────

    function _openRegistration() internal {
        wc.setRegisterDeadline(block.timestamp + 7 days);
    }

    /// @dev Make `player` a profile owner, fund + approve, and self-register.
    function _register(address player) internal {
        profile.setRegistered(player, true);
        hap.mint(player, REG_FEE);
        vm.startPrank(player);
        hap.approve(address(wc), REG_FEE);
        wc.registerTournament(REG_FEE);
        vm.stopPrank();
    }

    function _createBattle(address player0, address player1) internal {
        vm.warp(block.timestamp + 8 days);
        _callCreateBattle(player0, player1);
    }

    function _callCreateBattle(address player0, address player1) internal {
        vm.prank(liquidator);
        wc.createBattle(player0, player1);
    }

    function _callStopCreateBattle() internal {
        vm.prank(admin);
        wc.stopCreateBattle();
    }

    function _settleBattle(uint256 battleId, address winner) internal {
        vm.prank(liquidator);
        wc.settleBattle(battleId, winner);
    }

    function _closeBattle(uint256 battleId) internal {
        vm.prank(liquidator);
        wc.closeBattle(battleId);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // initialize
    // ═════════════════════════════════════════════════════════════════════════

    function test_Initialize_SetsStateAndRoles() public view {
        assertEq(wc.owner(), admin);
        assertTrue(wc.hasRole(wc.DEFAULT_ADMIN_ROLE(), admin));
        assertFalse(wc.hasRole(LIQUIDATOR_ROLE, admin));
        assertTrue(wc.hasRole(LIQUIDATOR_ROLE, liquidator));
        assertEq(address(wc.HapToken()), address(hap));
        assertEq(wc.registrationFee(), REG_FEE);
        assertEq(address(wc.HeroArenaProfileSC()), address(profile));
    }

    function test_OwnerCannotManageBattlesWithoutExplicitRole() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        vm.expectRevert();
        wc.createBattle(alice, bob);
        vm.prank(liquidator);
        vm.expectRevert();
        wc.stopCreateBattle();
        _createBattle(alice, bob);
        vm.expectRevert();
        wc.settleBattle(1, alice);
        vm.expectRevert();
        wc.closeBattle(1);
        wc.revokeRole(LIQUIDATOR_ROLE, liquidator);
        vm.prank(liquidator);
        vm.expectRevert();
        wc.closeBattle(1);
        wc.grantRole(LIQUIDATOR_ROLE, liquidator);
        _closeBattle(1);
        assertEq(wc.settledBattleCount(), 1);
    }

    function test_Initialize_RevertsOnSecondCall() public {
        vm.expectRevert(HeroArenaTournamentV1.AlreadyInitialized.selector);
        wc.initialize(admin, address(hap), address(profile), 128);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // M-1: ownership / role synchronization
    // ═════════════════════════════════════════════════════════════════════════

    function test_TransferOwnership_SyncsAdminRole() public {
        wc.transferOwnership(bob);
        assertEq(wc.owner(), bob);
        assertTrue(wc.hasRole(wc.DEFAULT_ADMIN_ROLE(), bob), "new owner gets admin role");
        assertFalse(wc.hasRole(wc.DEFAULT_ADMIN_ROLE(), admin), "old owner loses admin role");
    }

    function test_RenounceOwnership_DropsAdminRole() public {
        wc.renounceOwnership();
        assertEq(wc.owner(), address(0));
        assertFalse(wc.hasRole(wc.DEFAULT_ADMIN_ROLE(), admin));
    }

    // ═════════════════════════════════════════════════════════════════════════
    // registration
    // ═════════════════════════════════════════════════════════════════════════

    function test_Register_HappyPath() public {
        _openRegistration();
        _register(alice);

        assertTrue(wc.registeredPlayerAddresses(alice));
        assertEq(wc.paidFee(alice), REG_FEE);
        assertEq(hap.balanceOf(address(wc)), REG_FEE);
    }

    function test_Register_RevertsWhenClosed() public {
        profile.setRegistered(alice, true);
        vm.prank(alice);
        vm.expectRevert("Registration is closed");
        wc.registerTournament(REG_FEE);
    }

    function test_Register_RevertsWithoutProfile() public {
        _openRegistration();
        vm.prank(alice);
        vm.expectRevert("Profile not registered");
        wc.registerTournament(REG_FEE);
    }

    function test_Register_RevertsOnDuplicate() public {
        _openRegistration();
        _register(alice);
        profile.setRegistered(alice, true);
        vm.prank(alice);
        vm.expectRevert("Already registered");
        wc.registerTournament(REG_FEE);
    }

    function test_Register_RevertsWhenFeeExceedsMax() public {
        _openRegistration();
        profile.setRegistered(alice, true);
        vm.prank(alice);
        vm.expectRevert("Fee exceeds maximum");
        wc.registerTournament(REG_FEE - 1);
    }

    function test_AddRegisterPlayers_SkipsZeroAndDup_NoFee() public {
        _openRegistration();
        _register(alice);

        address[] memory players = new address[](3);
        players[0] = alice;          // already registered → skipped
        players[1] = address(0);     // zero → skipped
        players[2] = bob;            // new
        profile.setRegistered(bob, true);
        wc.addRegisterPlayerAddresses(players);

        assertTrue(wc.registeredPlayerAddresses(bob));
        assertEq(wc.paidFee(bob), 0, "owner-added players pay no fee");
    }

    function test_AddRegisterPlayers_RequiresOpenRegistration() public {
        address[] memory players = new address[](1);
        players[0] = bob;
        profile.setRegistered(bob, true);
        vm.expectRevert("Registration is closed");
        wc.addRegisterPlayerAddresses(players);
        _openRegistration();
        uint256 deadline = wc.registerDeadline();
        vm.warp(deadline);
        vm.expectRevert("Registration is closed");
        wc.addRegisterPlayerAddresses(players);
        _openRegistration();
        wc.setRegisterDeadline(0);
        vm.expectRevert("Registration is closed");
        wc.addRegisterPlayerAddresses(players);
        assertEq(wc.registeredPlayerCount(), 0);
    }

    function test_AddRegisterPlayers_MissingProfileRevertsWholeBatch() public {
        _openRegistration();
        address[] memory players = new address[](2);
        players[0] = alice;
        players[1] = bob;
        profile.setRegistered(alice, true);
        vm.expectRevert("Profile not registered");
        wc.addRegisterPlayerAddresses(players);
        assertFalse(wc.registeredPlayerAddresses(alice));
        assertFalse(wc.registeredPlayerAddresses(bob));
        assertEq(wc.registeredPlayerCount(), 0);
        assertEq(wc.registrationPlayerCount(), 0);
        profile.setRegistered(bob, true);
        wc.addRegisterPlayerAddresses(players);
        assertEq(wc.registeredPlayerCount(), 2);
        assertEq(wc.paidFee(alice), 0);
        assertEq(wc.paidFee(bob), 0);
    }

    function test_AddRegisterPlayers_OnlyOwner() public {
        address[] memory players = new address[](1);
        players[0] = bob;
        vm.prank(stranger);
        vm.expectRevert();
        wc.addRegisterPlayerAddresses(players);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Owner-only full registration refunds
    // ═════════════════════════════════════════════════════════════════════════

    function test_RefundAll_OnlyOwner() public {
        _openRegistration();
        _register(alice);
        vm.prank(alice);
        vm.expectRevert();
        wc.startRefundAll();
        assertTrue(wc.registeredPlayerAddresses(alice));
    }

    function test_NoSelfCancellation() public {
        _openRegistration();
        _register(alice);
        vm.prank(alice);
        (bool ok,) = address(wc).call(abi.encodeWithSignature("cancelRegistration()"));
        assertFalse(ok);
        assertTrue(wc.registeredPlayerAddresses(alice));
    }

    function test_GetRegisteredPlayers_CurrentUniqueAddresses() public {
        assertEq(wc.getRegisteredPlayers().length, 0);
        _openRegistration();
        _register(alice);
        address[] memory added = new address[](3);
        added[0] = bob;
        added[1] = alice;
        added[2] = address(0);
        profile.setRegistered(bob, true);
        wc.addRegisterPlayerAddresses(added);
        address[] memory players = wc.getRegisteredPlayers();
        assertEq(players.length, 2);
        assertEq(players[0], alice);
        assertEq(players[1], bob);
        wc.startRefundAll();
        wc.processRefunds(100);
        assertEq(wc.getRegisteredPlayers().length, 0);
        assertEq(wc.registeredPlayerCount(), 0);
        assertFalse(wc.isRegistrationOpen());
    }

    function test_RefundAll_RefundsEveryPlayerAndActualFees() public {
        _openRegistration();
        _register(alice);
        wc.updateRegistrationFee(REG_FEE / 2);
        _register(bob);
        address[] memory players = new address[](1);
        players[0] = carol;
        profile.setRegistered(carol, true);
        wc.addRegisterPlayerAddresses(players);
        wc.startRefundAll();
        wc.processRefunds(100);
        assertEq(hap.balanceOf(alice), REG_FEE);
        assertEq(hap.balanceOf(bob), REG_FEE);
        assertFalse(wc.registeredPlayerAddresses(alice));
        assertFalse(wc.registeredPlayerAddresses(bob));
        assertFalse(wc.registeredPlayerAddresses(carol));
        assertEq(wc.paidFee(alice), 0);
        assertEq(wc.paidFee(bob), 0);
        wc.processRefunds(100); // no double refund
        assertEq(wc.registeredPlayerCount(), 0);
    }

    function test_RefundThenBattle_RequiresOwnerResumeAndLocksRefunds() public {
        MockRefundERC20 token = new MockRefundERC20();
        hap = token;
        wc = new HeroArenaTournamentV1();
        wc.initialize(admin, address(token), address(profile), 128);
        wc.updateRegistrationFee(REG_FEE);
        wc.grantRole(LIQUIDATOR_ROLE, liquidator);
        _openRegistration();
        _register(alice);
        _register(bob);
        _register(carol);
        token.setBlockedRecipient(alice);
        wc.startRefundAll();
        vm.expectRevert("Refunds active");
        _callCreateBattle(alice, bob);
        wc.processRefunds(1);
        vm.expectRevert("Initial refunds incomplete");
        wc.resumeAllBattles();
        token.setBlockedRecipient(bob);
        wc.processRefunds(100);
        assertEq(wc.failedRefundCount(), 2);
        vm.prank(liquidator);
        vm.expectRevert();
        wc.resumeAllBattles();
        wc.resumeAllBattles();
        assertTrue(wc.battlesResumed());
        vm.expectRevert("Some players have no battle");
        _callStopCreateBattle();
        assertFalse(wc.battleCreationStopped());
        vm.expectRevert("Battles resumed");
        wc.processRefunds(100);
        address[] memory players = new address[](1);
        players[0] = alice;
        vm.expectRevert("Battles resumed");
        wc.retryFailedRefunds(players);
        vm.expectRevert("player0 not registered");
        _callCreateBattle(carol, bob);
        _callCreateBattle(alice, bob);
        _callStopCreateBattle();
        assertTrue(wc.canWithdrawHap());
        wc.claimFee(2 * REG_FEE);
        assertEq(hap.balanceOf(address(wc)), 0);
    }

    function test_RefundAll_AfterDeadlineWithoutBattle() public {
        _openRegistration();
        _register(alice);
        vm.warp(block.timestamp + 8 days);
        wc.startRefundAll();
        wc.processRefunds(100);
        assertEq(hap.balanceOf(alice), REG_FEE);
    }

    function test_RefundAll_RevertsAfterAnyBattleEvenWhenSettled() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _register(carol);
        _createBattle(alice, bob);
        vm.expectRevert("Battle already created");
        wc.startRefundAll();
        _settleBattle(1, alice);
        vm.expectRevert("Battle already created");
        wc.startRefundAll();
        assertTrue(wc.registeredPlayerAddresses(carol));
    }

    function test_RefundAll_SkipsFailureAndRetries() public {
        MockRefundERC20 token = new MockRefundERC20();
        hap = token;
        wc = new HeroArenaTournamentV1();
        wc.initialize(admin, address(hap), address(profile), 128);
        wc.updateRegistrationFee(REG_FEE);
        _openRegistration();
        _register(alice);
        _register(bob);
        token.setBlockedRecipient(alice);
        wc.startRefundAll();
        vm.expectEmit(true, false, false, false, address(wc));
        emit RefundSkipped(alice);
        wc.processRefunds(100);
        assertTrue(wc.registeredPlayerAddresses(alice));
        assertEq(wc.paidFee(alice), REG_FEE);
        address[] memory remaining = wc.getRegisteredPlayers();
        assertEq(remaining.length, 1);
        assertEq(remaining[0], alice);
        assertEq(hap.balanceOf(alice), 0);
        assertEq(hap.balanceOf(bob), REG_FEE);
        assertFalse(wc.registeredPlayerAddresses(bob));
        assertTrue(wc.refundFailed(alice));
        assertEq(wc.failedRefundCount(), 1);
        assertEq(wc.refundCursor(), 2);
        address[] memory retries = new address[](1);
        retries[0] = alice;
        wc.retryFailedRefunds(retries); // still blocked; no duplicate failure count
        assertEq(wc.failedRefundCount(), 1);
        token.setBlockedRecipient(address(0));
        wc.retryFailedRefunds(retries);
        assertEq(wc.failedRefundCount(), 0);
        assertFalse(wc.refundFailed(alice));
        assertEq(hap.balanceOf(alice), REG_FEE);
        assertEq(hap.balanceOf(bob), REG_FEE);
    }

    function test_RefundBatches_LocksPaginationAndProgress() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        (address[] memory page, uint256 next) = wc.getRegisteredPlayersPage(0, 1);
        assertEq(page.length, 1);
        assertEq(page[0], alice);
        assertEq(next, 1);
        wc.startRefundAll();
        assertEq(wc.refundPlayerCount(), 2);
        vm.expectRevert("Refunds already started");
        wc.startRefundAll();
        vm.expectRevert("Refunds started");
        wc.setRegisterDeadline(block.timestamp + 1 days);
        address[] memory added = new address[](1);
        added[0] = carol;
        vm.expectRevert("Refunds started");
        wc.addRegisterPlayerAddresses(added);
        vm.prank(carol);
        vm.expectRevert("Registration is closed");
        wc.registerTournament(REG_FEE);
        vm.expectRevert("Invalid batch size");
        wc.processRefunds(0);
        vm.expectRevert("Invalid batch size");
        wc.processRefunds(101);
        vm.prank(stranger);
        vm.expectRevert();
        wc.processRefunds(1);
        vm.expectRevert("Initial refunds incomplete");
        wc.retryFailedRefunds(added);
        wc.processRefunds(1);
        assertEq(wc.refundCursor(), 1);
        assertEq(wc.registeredPlayerCount(), 1);
        (page, next) = wc.getRegisteredPlayersPage(0, 1);
        assertEq(page.length, 0);
        assertEq(next, 1);
        (page, next) = wc.getRegisteredPlayersPage(next, 1);
        assertEq(page[0], bob);
        assertEq(next, wc.registrationPlayerCount());
        wc.processRefunds(1);
        assertEq(wc.refundCursor(), 2);
        assertEq(wc.registeredPlayerCount(), 0);
        vm.prank(stranger);
        vm.expectRevert();
        wc.retryFailedRefunds(added);
    }

    function test_RefundBatches_RequireStartAndHandleEmptyList() public {
        vm.expectRevert("Refunds not started");
        wc.processRefunds(1);
        address[] memory players = new address[](1);
        vm.expectRevert("Refunds not started");
        wc.retryFailedRefunds(players);
        wc.startRefundAll();
        wc.processRefunds(1);
        assertEq(wc.refundCursor(), 0);
        assertEq(wc.refundPlayerCount(), 0);
    }

    function test_RegistrationCap_AppliesToPaidAndFreePlayers() public {
        _openRegistration();
        address[] memory players = new address[](127);
        for (uint256 i; i < players.length; ++i) {
            players[i] = address(uint160(i + 1000));
            profile.setRegistered(players[i], true);
        }
        wc.addRegisterPlayerAddresses(players);
        assertEq(wc.maxRegisteredPlayers(), 128);
        _register(alice);
        profile.setRegistered(bob, true);
        hap.mint(bob, REG_FEE);
        vm.startPrank(bob);
        hap.approve(address(wc), REG_FEE);
        vm.expectRevert("Registration limit reached");
        wc.registerTournament(REG_FEE);
        vm.stopPrank();
        assertEq(hap.balanceOf(bob), REG_FEE);
        assertEq(wc.paidFee(bob), 0);
        assertFalse(wc.registeredPlayerAddresses(bob));
        address[] memory extra = new address[](1);
        extra[0] = bob;
        vm.expectRevert("Registration limit reached");
        wc.addRegisterPlayerAddresses(extra);
        assertEq(wc.registeredPlayerCount(), 128);
    }

    function test_RefundBatches_MoreThanMaximumBatch() public {
        address[] memory players = new address[](105);
        _openRegistration();
        for (uint256 i = 0; i < players.length; ++i) {
            players[i] = address(uint160(i + 1000));
            profile.setRegistered(players[i], true);
        }
        wc.addRegisterPlayerAddresses(players);
        wc.startRefundAll();
        wc.processRefunds(100);
        assertEq(wc.refundCursor(), 100);
        assertEq(wc.registeredPlayerCount(), 5);
        wc.processRefunds(100);
        assertEq(wc.refundCursor(), 105);
        assertEq(wc.registeredPlayerCount(), 0);
        (address[] memory page, uint256 next) = wc.getRegisteredPlayersPage(105, 100);
        assertEq(page.length, 0);
        assertEq(next, 105);
        vm.expectRevert("Invalid cursor");
        wc.getRegisteredPlayersPage(106, 1);
        vm.expectRevert("Invalid page size");
        wc.getRegisteredPlayersPage(0, 101);
        address[] memory empty = new address[](0);
        vm.expectRevert("Invalid batch size");
        wc.retryFailedRefunds(empty);
    }

    event RefundSkipped(address indexed player);

    function test_RefundSeat_OnlySelf() public {
        vm.prank(stranger);
        vm.expectRevert("Only self");
        wc.refundSeat(alice);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // battle lifecycle
    // ═════════════════════════════════════════════════════════════════════════

    function test_StopCreateBattle_RequiresDeadlineOrZero() public {
        _openRegistration();
        uint256 deadline = wc.registerDeadline();
        vm.warp(deadline - 1);
        vm.expectRevert("Registration deadline not reached");
        _callStopCreateBattle();
        assertFalse(wc.battleCreationStopped());
        vm.warp(deadline);
        _callStopCreateBattle();
        assertTrue(wc.battleCreationStopped());
    }

    function test_StopCreateBattle_ZeroDeadline() public {
        assertEq(wc.registerDeadline(), 0);
        _callStopCreateBattle();
        assertTrue(wc.battleCreationStopped());
    }

    function test_StopCreateBattle_PermanentAndExistingBattleCanSettle() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _register(carol);
        _createBattle(alice, bob);
        vm.prank(stranger);
        vm.expectRevert();
        wc.stopCreateBattle();
        assertFalse(wc.battleCreationStopped());
        vm.expectRevert("Some players have no battle");
        _callStopCreateBattle();
        _createBattle(alice, carol);
        _callStopCreateBattle();
        assertTrue(wc.battleCreationStopped());
        vm.expectRevert("Battle creation permanently stopped");
        _callCreateBattle(alice, carol);
        vm.expectRevert("Battle creation permanently stopped");
        _callStopCreateBattle();
        _settleBattle(1, alice);
        assertEq(wc.settledBattleCount(), 1);
        assertTrue(wc.canWithdrawHap());
        wc.transferOwnership(bob);
        vm.expectRevert("Battle creation permanently stopped");
        _callCreateBattle(bob, carol);
    }

    function test_CreateBattle_SeatsBothPlayers() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _createBattle(alice, bob);

        assertEq(wc.getBattleCount(), 1);
        assertEq(wc.getBattleIdByPlayers(alice, bob), 1);
        assertEq(wc.getBattleIdByPlayers(bob, alice), 1);

        HeroArenaTournamentV1.BattleInfo memory b = wc.getBattleInfo(1);
        assertEq(b.player0Address, alice);
        assertEq(b.player1Address, bob);
        assertFalse(b.isEnded);
    }

    function test_CreateBattle_RevertsOnUnregistered() public {
        _openRegistration();
        _register(alice);
        vm.expectRevert("player1 not registered");
        _createBattle(alice, bob);
    }

    function test_CreateBattle_RevertsOnSamePlayer() public {
        _openRegistration();
        _register(alice);
        vm.expectRevert("Players must differ");
        _createBattle(alice, alice);
    }

    function test_CreateBattle_FourPlayerRoundRobinAndUniquePairs() public {
        _openRegistration();
        address[4] memory players = [alice, bob, carol, stranger];
        for (uint256 i = 0; i < players.length; ++i) _register(players[i]);
        assertEq(wc.getBattleIdByPlayers(alice, bob), 0);
        uint256 id;
        for (uint256 i = 0; i < players.length; ++i) {
            for (uint256 j = i + 1; j < players.length; ++j) {
                _createBattle(players[i], players[j]);
                ++id;
                assertEq(wc.getBattleIdByPlayers(players[i], players[j]), id);
                assertEq(wc.getBattleIdByPlayers(players[j], players[i]), id);
                HeroArenaTournamentV1.BattleInfo memory battle = wc.getBattleInfo(id);
                assertEq(battle.player0Address, players[i]);
                assertEq(battle.player1Address, players[j]);
                assertFalse(battle.isEnded);
            }
        }
        assertEq(wc.getBattleCount(), 6);
        vm.expectRevert("Player pair already exists");
        _callCreateBattle(alice, bob);
        vm.expectRevert("Player pair already exists");
        _callCreateBattle(bob, alice);
        _settleBattle(1, alice);
        vm.expectRevert("Player pair already exists");
        _callCreateBattle(bob, alice);
        assertEq(wc.getBattleCount(), 6);
        assertEq(wc.settledBattleCount(), 1);
    }

    function test_CreateBattle_OnlyLiquidator() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        vm.warp(block.timestamp + 8 days);
        vm.prank(stranger);
        vm.expectRevert();
        wc.createBattle(alice, bob);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // settlement
    // ═════════════════════════════════════════════════════════════════════════

    function test_Settle_DoesNotChangeClaimableFees() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _createBattle(alice, bob);

        _settleBattle(1, alice);

        HeroArenaTournamentV1.BattleInfo memory b = wc.getBattleInfo(1);
        assertTrue(b.isEnded);
        assertEq(b.winner, alice);
        assertFalse(b.isDraw);
        _callStopCreateBattle();
        // Settlement does not replace the permanent-stop requirement.
        assertEq(wc.claimableFee(), 2 * REG_FEE);
    }

    function test_Settle_OnlyLiquidator() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _createBattle(alice, bob);
        vm.prank(stranger);
        vm.expectRevert();
        wc.settleBattle(1, alice);
    }

    function test_Settle_RevertsOnInvalidWinner() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _createBattle(alice, bob);
        vm.expectRevert("Invalid winner address");
        _settleBattle(1, carol);
    }

    function test_Settle_RevertsOnDoubleSettle() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _createBattle(alice, bob);
        _settleBattle(1, alice);
        vm.expectRevert("Battle already ended");
        _settleBattle(1, alice);
    }

    function test_Settle_RevertsOnNonexistentBattle() public {
        vm.expectRevert("Battle does not exist");
        _settleBattle(999, alice);
    }

    event BattleClosed(uint256 indexed battleId);

    function test_CloseBattle_DrawIsTerminalAndKeepsPairUsed() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _createBattle(alice, bob);
        vm.expectEmit(true, false, false, false, address(wc));
        emit BattleClosed(1);
        _closeBattle(1);
        HeroArenaTournamentV1.BattleInfo memory b = wc.getBattleInfo(1);
        assertTrue(b.isEnded);
        assertTrue(b.isDraw);
        assertEq(b.winner, address(0));
        assertEq(wc.settledBattleCount(), 1);
        assertEq(hap.balanceOf(address(wc)), 2 * REG_FEE);
        vm.expectRevert("Battle already ended");
        _closeBattle(1);
        vm.expectRevert("Battle already ended");
        _settleBattle(1, alice);
        vm.expectRevert("Player pair already exists");
        _callCreateBattle(bob, alice);
        assertEq(wc.settledBattleCount(), 1);
    }

    function test_CloseBattle_PermissionExistenceAndAlreadyWon() public {
        vm.expectRevert("Battle does not exist");
        _closeBattle(999);
        _openRegistration();
        _register(alice);
        _register(bob);
        _createBattle(alice, bob);
        vm.prank(stranger);
        vm.expectRevert();
        wc.closeBattle(1);
        assertEq(wc.settledBattleCount(), 0);
        _settleBattle(1, alice);
        vm.expectRevert("Battle already ended");
        _closeBattle(1);
        HeroArenaTournamentV1.BattleInfo memory b = wc.getBattleInfo(1);
        assertEq(b.winner, alice);
        assertFalse(b.isDraw);
    }

    function test_CloseBattle_DrawCountsTowardSettledCount() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _register(carol);
        _createBattle(alice, bob);
        _createBattle(alice, carol);
        _closeBattle(1);
        _settleBattle(2, alice);
        assertEq(wc.settledBattleCount(), 2);
    }

    // ═════════════════════════════════════════════════════════════════════════
    // claimFee / rescue
    // ═════════════════════════════════════════════════════════════════════════

    function test_ClaimFee_RequiresFirstBattle() public {
        _openRegistration();
        _register(alice);
        assertEq(wc.claimableFee(), 0, "first battle required");

        vm.expectRevert("HAP withdrawal conditions not met");
        wc.claimFee(1);
    }

    function test_ClaimFee_WithdrawsAllFeesBeforeSettlement() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _register(carol);
        _createBattle(alice, bob);
        assertEq(wc.participatedPlayerCount(), 2);
        assertEq(wc.claimableFee(), 0);
        vm.expectRevert("HAP withdrawal conditions not met");
        wc.claimFee(REG_FEE);
        vm.expectRevert("HAP withdrawal conditions not met");
        wc.rescueExtraTokens(address(hap), admin, REG_FEE);
        _createBattle(alice, carol);
        assertEq(wc.participatedPlayerCount(), 3);
        _callStopCreateBattle();
        assertTrue(wc.canWithdrawHap());
        assertEq(wc.claimableFee(), 3 * REG_FEE);
        uint256 before = hap.balanceOf(admin);
        wc.claimFee(3 * REG_FEE);
        assertEq(hap.balanceOf(admin) - before, 3 * REG_FEE);
        assertEq(wc.claimableFee(), 0);
        _settleBattle(1, alice); // settlement does not release or subtract fees
    }

    function test_Rescue_HapRequiresFirstBattle() public {
        _openRegistration();
        _register(alice);
        vm.expectRevert("HAP withdrawal conditions not met");
        wc.rescueExtraTokens(address(hap), admin, 1);
        _register(bob);
        _createBattle(alice, bob);
        _callStopCreateBattle();
        wc.rescueExtraTokens(address(hap), stranger, 2 * REG_FEE);
        assertEq(hap.balanceOf(stranger), 2 * REG_FEE);
    }

    function test_CreateBattle_RequiresExpiredNonzeroDeadline() public {
        address[] memory players = new address[](2);
        players[0] = alice;
        players[1] = bob;
        _openRegistration();
        profile.setRegistered(alice, true);
        profile.setRegistered(bob, true);
        wc.addRegisterPlayerAddresses(players);
        wc.setRegisterDeadline(0);
        vm.expectRevert("Registration deadline not reached");
        _callCreateBattle(alice, bob);
        _openRegistration();
        uint256 deadline = wc.registerDeadline();
        vm.warp(deadline - 1);
        vm.expectRevert("Registration deadline not reached");
        _callCreateBattle(alice, bob);
        wc.setRegisterDeadline(0);
        vm.expectRevert("Registration deadline not reached");
        _callCreateBattle(alice, bob);
        wc.setRegisterDeadline(block.timestamp + 1);
        vm.warp(block.timestamp + 1);
        _callCreateBattle(alice, bob);
        assertEq(wc.getBattleCount(), 1);
    }

    function test_Rescue_RecoversForeignToken() public {
        strayToken.mint(address(wc), 5e18); // stray tokens
        wc.rescueExtraTokens(address(strayToken), stranger, 5e18);
        assertEq(strayToken.balanceOf(stranger), 5e18);
    }

    function test_FirstBattlePermanentlyLocksRegistration() public {
        _openRegistration();
        _register(alice);
        _register(bob);
        _register(carol);
        address[] memory added = new address[](1);
        added[0] = stranger;
        profile.setRegistered(stranger, true);
        wc.addRegisterPlayerAddresses(added);
        _createBattle(alice, bob);
        assertFalse(wc.isRegistrationOpen());
        vm.expectRevert("Battle already created");
        wc.setRegisterDeadline(block.timestamp + 1 days);
        vm.expectRevert("Battle already created");
        wc.setRegisterDeadline(0);
        vm.expectRevert("Registration is closed");
        wc.registerTournament(REG_FEE);
        vm.expectRevert("Registration is closed");
        wc.addRegisterPlayerAddresses(added);
        _settleBattle(1, alice);
        vm.expectRevert("Battle already created");
        wc.setRegisterDeadline(block.timestamp + 1 days);
        _callCreateBattle(carol, stranger);
        assertEq(wc.getBattleCount(), 2);
    }

    function test_SetRegisterDeadline_RejectsPast() public {
        vm.warp(1000);
        vm.expectRevert("Deadline must be in the future");
        wc.setRegisterDeadline(500);
    }

    // Allow native currency recovery tests.
    receive() external payable {}
}
