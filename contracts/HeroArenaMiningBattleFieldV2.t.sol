// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {HeroArenaMiningBattleFieldV1} from "./HeroArenaMiningBattleFieldV1.sol";
import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {HeroArenaMiningBattleFieldV2} from "./HeroArenaMiningBattleFieldV2.sol";
import {HeroArenaBattleFields} from "./HeroArenaBattleFields.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

import {MockFeeOnTransferERC20} from "./mocks/MockFeeOnTransferERC20.sol";
import {MockLegacyBattleFields, MockBattleFieldReentrantToken} from "./mocks/MockBattleFieldV2Dependencies.sol";

contract HeroArenaMiningBattleFieldV2Test is Test {
    uint256 constant PRICE = 100 ether;
    HeroArenaMiningBattleFieldV2 mining;
    HeroArenaBattleFields battleFields;
    MockERC20 hap;
    address user = makeAddr("user");
    address recipient = makeAddr("recipient");
    address newOwner = makeAddr("newOwner");

    function setUp() public {
        hap = new MockERC20();
        battleFields = new HeroArenaBattleFields();
        mining = new HeroArenaMiningBattleFieldV2(
            IERC20(address(hap)), battleFields, PRICE
        );
        battleFields.setBattleFieldNameAndCreatedTimestamp(2, "Existing battlefield");
        battleFields.transferOwnership(address(mining));
        mining.initializeBattleFields();
        hap.mint(user, 2_000 ether);
        vm.prank(user); hap.approve(address(mining), type(uint256).max);
    }

    function test_InitializationPreservesMetadata() public view {
        assertEq(address(mining.PaymentToken()), address(hap));
        assertEq(address(mining.heroArenaBattleFieldsSC()), address(battleFields));
        assertEq(mining.nftPrice(), PRICE);
        assertEq(battleFields.owner(), address(mining));
        assertTrue(mining.battleFieldsInitialized());
        uint8[] memory ids = new uint8[](8);
        for (uint8 i; i < 8; i++) ids[i] = i + 2;
        (string[] memory names, ) = battleFields.getBattleFieldNameAndCreatedTimestampBatch(ids);
        assertEq(names[0], "Existing battlefield");
        assertEq(names[7], "");
    }

    function test_DeploysBeforeOwnershipTransferAndInitializesOnlyOnce() public {
        HeroArenaBattleFields otherBattleFields = new HeroArenaBattleFields();
        HeroArenaMiningBattleFieldV2 otherMining = new HeroArenaMiningBattleFieldV2(
            IERC20(address(hap)), otherBattleFields, PRICE
        );

        vm.expectRevert("V2 is not BattleFields owner");
        otherMining.initializeBattleFields();

        otherBattleFields.transferOwnership(address(otherMining));
        otherMining.initializeBattleFields();
        assertTrue(otherMining.battleFieldsInitialized());

        vm.expectRevert("BattleFields already initialized");
        otherMining.initializeBattleFields();
    }

    function test_InitializeBattleFieldsIsOwnerOnly() public {
        HeroArenaBattleFields otherBattleFields = new HeroArenaBattleFields();
        HeroArenaMiningBattleFieldV2 otherMining = new HeroArenaMiningBattleFieldV2(
            IERC20(address(hap)), otherBattleFields, PRICE
        );
        otherBattleFields.transferOwnership(address(otherMining));
        vm.prank(user);
        vm.expectRevert();
        otherMining.initializeBattleFields();
    }

    function test_MintEveryValidId() public {
        mining.updateAvailableClaim(true);
        vm.startPrank(user);
        for (uint8 id = 2; id < 10; id++) mining.mintNFT(id);
        vm.stopPrank();
        assertEq(battleFields.balanceOf(user), 8);
        assertEq(hap.balanceOf(address(mining)), PRICE * 8);
        for (uint8 id = 2; id < 10; id++) assertEq(battleFields.battleFieldCount(id), 1);
    }

    function test_CannotBuySameBattleFieldWhileCurrentlyOwned() public {
        mining.updateAvailableClaim(true);
        vm.startPrank(user);
        mining.mintNFT(2);
        vm.expectRevert("BattleField already owned");
        mining.mintNFT(2);
        vm.stopPrank();

        assertEq(battleFields.balanceOf(user), 1);
        assertEq(hap.balanceOf(address(mining)), PRICE);
    }

    function test_CanBuySameBattleFieldAgainAfterTransfer() public {
        mining.updateAvailableClaim(true);
        vm.startPrank(user);
        mining.mintNFT(2);
        battleFields.transferFrom(user, recipient, 1);
        mining.mintNFT(2);
        vm.stopPrank();

        assertTrue(battleFields.hasBattleField(user, 2));
        assertTrue(battleFields.hasBattleField(recipient, 2));
        assertEq(battleFields.balanceOf(user), 1);
        assertEq(hap.balanceOf(address(mining)), PRICE * 2);
    }

    function test_MintRejectsBothIdBoundaries() public {
        mining.updateAvailableClaim(true);
        vm.prank(user);
        vm.expectRevert("Input battleFieldId too low"); mining.mintNFT(1);
        vm.prank(user);
        vm.expectRevert("Input battleFieldId unavailable"); mining.mintNFT(10);
    }

    function test_MintDisabledAndEvent() public {
        vm.prank(user);
        vm.expectRevert("Cannot claim"); mining.mintNFT(2);
        mining.updateAvailableClaim(true);
        vm.expectEmit(true, true, true, true);
        emit HeroArenaMiningBattleFieldV2.BattleFieldMinted(user, 1, 9);
        vm.prank(user); mining.mintNFT(9);
    }

    function test_UpdatePriceEventAndNewPriceIsCharged() public {
        vm.expectEmit(false, false, false, true);
        emit HeroArenaMiningBattleFieldV2.BattleFieldPriceUpdated(25 ether);
        mining.updateNFTPrice(25 ether);
        mining.updateAvailableClaim(true);
        vm.prank(user); mining.mintNFT(2);
        assertEq(hap.balanceOf(address(mining)), 25 ether);
    }

    function test_AdminFunctionsAreOwnerOnly() public {
        vm.startPrank(user);
        vm.expectRevert(); mining.updateAvailableClaim(true);
        vm.expectRevert(); mining.updateNFTPrice(1);
        vm.expectRevert(); mining.proposeNFTContractOwnership(newOwner);
        vm.expectRevert(); mining.claimFee(0);
        vm.stopPrank();
    }

    function test_ClaimFeeAndTwoStepNFTContractOwnership() public {
        mining.updateAvailableClaim(true);
        vm.prank(user); mining.mintNFT(2);
        mining.claimFee(PRICE);
        assertEq(hap.balanceOf(address(this)), PRICE);
        mining.proposeNFTContractOwnership(newOwner);
        vm.prank(user);
        vm.expectRevert("Not the pending owner"); mining.acceptNFTContractOwnership();
        vm.prank(newOwner); mining.acceptNFTContractOwnership();
        assertEq(battleFields.owner(), newOwner);
        assertEq(mining.pendingNFTContractOwner(), address(0));
    }

    function test_ConstructorRejectsZeroAndEOAAddresses() public {
        vm.expectRevert("PaymentToken cannot be zero");
        new HeroArenaMiningBattleFieldV2(IERC20(address(0)), battleFields, PRICE);
        vm.expectRevert("PaymentToken must be a contract");
        new HeroArenaMiningBattleFieldV2(IERC20(user), battleFields, PRICE);
        vm.expectRevert("BattleFields cannot be zero");
        new HeroArenaMiningBattleFieldV2(hap, HeroArenaBattleFields(address(0)), PRICE);
        vm.expectRevert("BattleFields must be a contract");
        new HeroArenaMiningBattleFieldV2(hap, HeroArenaBattleFields(user), PRICE);
    }

    function test_MintBeforeInitializationFails() public {
        HeroArenaMiningBattleFieldV2 other = new HeroArenaMiningBattleFieldV2(hap, battleFields, PRICE);
        other.updateAvailableClaim(true);
        vm.expectRevert("BattleFields not initialized");
        other.mintNFT(2);
    }

    function test_FailedPaymentRollsBackMint() public {
        mining.updateAvailableClaim(true);
        vm.prank(user); hap.approve(address(mining), 0);
        vm.prank(user); vm.expectRevert(); mining.mintNFT(2);
        assertEq(battleFields.totalSupply(), 0);
        assertEq(hap.balanceOf(address(mining)), 0);
        vm.prank(user); hap.approve(address(mining), type(uint256).max);
        uint256 balance = hap.balanceOf(user);
        vm.prank(user); hap.transfer(recipient, balance);
        vm.prank(user); vm.expectRevert(); mining.mintNFT(2);
        assertEq(battleFields.totalSupply(), 0);
    }

    function test_RejectsUnderpaymentAndRollsBackTokenBurn() public {
        MockFeeOnTransferERC20 token = new MockFeeOnTransferERC20();
        HeroArenaBattleFields nft = new HeroArenaBattleFields();
        HeroArenaMiningBattleFieldV2 other = new HeroArenaMiningBattleFieldV2(token, nft, PRICE);
        nft.transferOwnership(address(other));
        other.initializeBattleFields();
        other.updateAvailableClaim(true);
        token.mint(user, PRICE);
        vm.startPrank(user);
        token.approve(address(other), PRICE);
        vm.expectRevert("Incorrect payment received"); other.mintNFT(2);
        vm.stopPrank();
        assertEq(token.balanceOf(user), PRICE);
        assertEq(token.totalSupply(), PRICE);
        assertEq(token.balanceOf(address(other)), 0);
        assertEq(nft.totalSupply(), 0);
    }

    function test_PaymentCallbackCannotReenterMint() public {
        MockBattleFieldReentrantToken token = new MockBattleFieldReentrantToken();
        HeroArenaBattleFields nft = new HeroArenaBattleFields();
        HeroArenaMiningBattleFieldV2 other = new HeroArenaMiningBattleFieldV2(token, nft, PRICE);
        nft.transferOwnership(address(other));
        other.initializeBattleFields();
        other.updateAvailableClaim(true);
        token.attack(address(other));
        assertFalse(token.reentrySucceeded());
        assertEq(nft.balanceOf(address(token)), 1);
        assertEq(token.balanceOf(address(other)), PRICE);
    }

    function test_LegacyQueriesDetectExistingNFTAndPermitRepurchaseAfterTransfer() public {
        MockLegacyBattleFields legacy = new MockLegacyBattleFields();
        legacy.mint(user, 2);
        HeroArenaMiningBattleFieldV2 other = new HeroArenaMiningBattleFieldV2(hap, HeroArenaBattleFields(address(legacy)), PRICE);
        legacy.transferOwnership(address(other));
        other.initializeBattleFields();
        other.updateAvailableClaim(true);
        vm.startPrank(user);
        hap.approve(address(other), type(uint256).max);
        vm.expectRevert("BattleField already owned"); other.mintNFT(2);
        legacy.transferFrom(user, recipient, 1);
        other.mintNFT(2);
        vm.stopPrank();
        assertEq(legacy.balanceOf(user), 1);
        assertEq(hap.balanceOf(address(other)), PRICE);
    }

    function test_ZeroPriceAndCancelledOrReplacedOwnershipProposal() public {
        mining.updateNFTPrice(0);
        mining.updateAvailableClaim(true);
        vm.prank(user); mining.mintNFT(2);
        assertEq(hap.balanceOf(address(mining)), 0);
        mining.proposeNFTContractOwnership(user);
        mining.proposeNFTContractOwnership(newOwner);
        vm.prank(user); vm.expectRevert("Not the pending owner"); mining.acceptNFTContractOwnership();
        mining.proposeNFTContractOwnership(address(0));
        vm.prank(newOwner); vm.expectRevert("Not the pending owner"); mining.acceptNFTContractOwnership();
        assertEq(battleFields.owner(), address(mining));
    }

    function test_OwnershipHandoffMakesMintRevertAndRefundsPayment() public {
        mining.updateAvailableClaim(true);
        mining.proposeNFTContractOwnership(newOwner);
        vm.prank(newOwner); mining.acceptNFTContractOwnership();
        vm.prank(user); vm.expectRevert(); mining.mintNFT(2);
        assertEq(hap.balanceOf(user), 2_000 ether);
        assertEq(hap.balanceOf(address(mining)), 0);
        assertEq(battleFields.totalSupply(), 0);
    }

    function test_MigrateFromV1ViaAdminPreservesNFTsAndMetadata() public {
        HeroArenaBattleFields nft = new HeroArenaBattleFields();
        HeroArenaMiningBattleFieldV1 v1 = new HeroArenaMiningBattleFieldV1(hap, nft, PRICE);
        nft.transferOwnership(address(v1));
        v1.initializeBattleFields();
        v1.updateAvailableClaim(true);
        vm.startPrank(user);
        hap.approve(address(v1), PRICE);
        v1.mintNFT(2);
        vm.stopPrank();
        uint8[] memory ids = new uint8[](1);
        ids[0] = 2;
        (string[] memory namesBefore, uint256[] memory timesBefore) = nft.getBattleFieldNameAndCreatedTimestampBatch(ids);
        HeroArenaMiningBattleFieldV2 v2 = new HeroArenaMiningBattleFieldV2(hap, nft, PRICE);
        v1.updateAvailableClaim(false);
        v1.proposeNFTContractOwnership(address(this));
        v1.acceptNFTContractOwnership();
        nft.transferOwnership(address(v2));
        vm.warp(block.timestamp + 100);
        v2.initializeBattleFields();
        v2.updateAvailableClaim(true);
        (string[] memory namesAfter, uint256[] memory timesAfter) = nft.getBattleFieldNameAndCreatedTimestampBatch(ids);
        assertEq(namesAfter[0], namesBefore[0]);
        assertEq(timesAfter[0], timesBefore[0]);
        assertEq(nft.ownerOf(1), user);
        vm.startPrank(user);
        hap.approve(address(v2), type(uint256).max);
        vm.expectRevert("BattleField already owned"); v2.mintNFT(2);
        v2.mintNFT(3);
        vm.stopPrank();
        assertEq(nft.ownerOf(2), user);
        assertEq(nft.totalSupply(), 2);
        assertEq(hap.balanceOf(address(v1)), PRICE);
        assertEq(hap.balanceOf(address(v2)), PRICE);
        v1.claimFee(PRICE);
        assertEq(hap.balanceOf(address(v1)), 0);
    }
}
