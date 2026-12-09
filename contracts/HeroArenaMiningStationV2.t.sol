// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {HeroArenaMiningStationV2} from "./HeroArenaMiningStationV2.sol";
import {HeroArenaFrames} from "./HeroArenaFrames.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract HeroArenaMiningStationV2Test is Test {
    uint256 constant PRICE = 100 ether;
    HeroArenaMiningStationV2 station;
    HeroArenaFrames frames;
    MockERC20 hap;
    address user = makeAddr("user");
    address recipient = makeAddr("recipient");
    address newOwner = makeAddr("newOwner");

    function setUp() public {
        hap = new MockERC20();
        frames = new HeroArenaFrames();
        station = new HeroArenaMiningStationV2(IERC20(address(hap)), frames, PRICE);
        frames.setFrameNameAndCreatedTimestamp(1, "Sapphire_v0");
        frames.transferOwnership(address(station));
        station.initializeFrames();
        hap.mint(user, 1_000 ether);
        vm.prank(user);
        hap.approve(address(station), type(uint256).max);
    }

    function test_InitializationConfiguresFrameOne() public view {
        assertEq(address(station.PaymentToken()), address(hap));
        assertEq(address(station.heroArenaFramesSC()), address(frames));
        assertEq(station.nftPrice(), PRICE);
        assertEq(frames.owner(), address(station));
        assertTrue(station.framesInitialized());
        uint8[] memory ids = new uint8[](1);
        ids[0] = 1;
        (string[] memory names, ) = frames.getFrameNameAndCreatedTimestampBatch(ids);
        assertEq(names[0], "Sapphire_v0");
    }

    function test_AllSeasonFramesHaveMetadataAndCanBePurchased() public {
        uint8[] memory ids = new uint8[](9);
        for (uint8 i = 0; i < 9; i++) ids[i] = i + 2;
        (string[] memory names, uint256[] memory timestamps) = frames.getFrameNameAndCreatedTimestampBatch(ids);
        station.updateAvailableClaim(true);
        for (uint8 i = 0; i < 9; i++) {
            assertEq(names[i], string.concat("S", vm.toString(uint256(i + 1))));
            assertEq(timestamps[i], block.timestamp);
            vm.prank(user);
            station.mintNFT_to(ids[i], user);
            assertTrue(frames.hasFrame(user, ids[i]));
            assertEq(frames.frameCount(ids[i]), 1);
        }
        vm.prank(user);
        station.mintNFT_to(1, user);
        assertEq(frames.balanceOf(user), 10);
        assertEq(hap.balanceOf(address(station)), PRICE * 10);
    }

    function test_FailedPaymentDoesNotMintOrCollectFees() public {
        station.updateAvailableClaim(true);
        vm.prank(user);
        hap.approve(address(station), 0);
        vm.expectRevert();
        vm.prank(user);
        station.mintNFT_to(2, user);
        assertEq(frames.totalSupply(), 0);
        assertEq(hap.balanceOf(address(station)), 0);
        assertEq(hap.balanceOf(user), 1_000 ether);
    }

    function test_CannotMintBeforeInitialization() public {
        HeroArenaFrames otherFrames = new HeroArenaFrames();
        HeroArenaMiningStationV2 otherStation = new HeroArenaMiningStationV2(IERC20(address(hap)), otherFrames, PRICE);
        otherStation.updateAvailableClaim(true);
        vm.expectRevert("Frames not initialized");
        vm.prank(user);
        otherStation.mintNFT_to(2, user);
    }

    function test_DeploysBeforeOwnershipTransferAndInitializesOnlyOnce() public {
        HeroArenaFrames otherFrames = new HeroArenaFrames();
        HeroArenaMiningStationV2 otherStation =
            new HeroArenaMiningStationV2(IERC20(address(hap)), otherFrames, PRICE);
        vm.expectRevert("V1 is not Frames owner");
        otherStation.initializeFrames();
        otherFrames.transferOwnership(address(otherStation));
        otherStation.initializeFrames();
        vm.expectRevert("Frames already initialized");
        otherStation.initializeFrames();
    }

    function test_MintsFrameOneAndCollectsFee() public {
        station.updateAvailableClaim(true);
        vm.expectEmit(true, true, true, true);
        emit HeroArenaMiningStationV2.FrameMinted(user, 1, 1);
        vm.prank(user);
        station.mintNFT_to(1, user);
        assertEq(frames.balanceOf(user), 1);
        assertEq(frames.frameCount(1), 1);
        assertEq(hap.balanceOf(address(station)), PRICE);
    }

    function test_RejectsDisabledAndInvalidFrameIds() public {
        vm.prank(user);
        vm.expectRevert("Cannot claim");
        station.mintNFT_to(1, user);
        station.updateAvailableClaim(true);
        vm.prank(user);
        vm.expectRevert("Input frameId too low");
        station.mintNFT_to(0, user);
        vm.prank(user);
        vm.expectRevert("Input frameId unavailable");
        station.mintNFT_to(11, user);
    }

    function test_CannotBuySameFrameWhileCurrentlyOwned() public {
        station.updateAvailableClaim(true);
        vm.startPrank(user);
        station.mintNFT_to(1, user);
        vm.expectRevert("Frame already owned");
        station.mintNFT_to(1, user);
        vm.stopPrank();
        assertEq(hap.balanceOf(address(station)), PRICE);
    }

    function test_CanBuySameFrameAgainAfterTransfer() public {
        station.updateAvailableClaim(true);
        vm.startPrank(user);
        station.mintNFT_to(1, user);
        frames.transferFrom(user, recipient, 1);
        station.mintNFT_to(1, user);
        vm.stopPrank();
        assertTrue(frames.hasFrame(user, 1));
        assertTrue(frames.hasFrame(recipient, 1));
        assertEq(hap.balanceOf(address(station)), PRICE * 2);
    }

    function test_UpdatePriceChangesNextMintFee() public {
        station.updateNFTPrice(25 ether);
        station.updateAvailableClaim(true);
        vm.prank(user);
        station.mintNFT_to(1, user);
        assertEq(hap.balanceOf(address(station)), 25 ether);
    }

    function test_CallerPaysAndRecipientReceivesNFT() public {
        station.updateAvailableClaim(true);
        vm.expectEmit(true, true, true, true);
        emit HeroArenaMiningStationV2.FrameMinted(recipient, 1, 2);
        vm.prank(user);
        station.mintNFT_to(2, recipient);
        assertEq(frames.ownerOf(1), recipient);
        assertEq(frames.balanceOf(user), 0);
        assertEq(hap.balanceOf(user), 900 ether);
        assertEq(hap.balanceOf(recipient), 0);
        assertEq(hap.balanceOf(address(station)), PRICE);
    }

    function test_DuplicateCheckUsesRecipientRatherThanPayer() public {
        station.updateAvailableClaim(true);
        vm.startPrank(user);
        station.mintNFT_to(1, user);
        station.mintNFT_to(1, recipient);
        vm.expectRevert("Frame already owned");
        station.mintNFT_to(1, recipient);
        vm.stopPrank();
        // A different payer also cannot buy a duplicate for the recipient.
        vm.expectRevert("Frame already owned");
        station.mintNFT_to(1, recipient);
        assertEq(frames.balanceOf(recipient), 1);
        assertEq(hap.balanceOf(address(station)), PRICE * 2);
    }

    function test_ZeroRecipientRevertsBeforePayment() public {
        station.updateAvailableClaim(true);
        vm.expectRevert("Recipient cannot be zero");
        vm.prank(user);
        station.mintNFT_to(2, address(0));
        assertEq(hap.balanceOf(user), 1_000 ether);
        assertEq(hap.balanceOf(address(station)), 0);
        assertEq(frames.totalSupply(), 0);
    }

    function test_OriginalMintNFTStillMintsToCaller() public {
        station.updateAvailableClaim(true);
        vm.prank(user);
        station.mintNFT(10);
        assertEq(frames.ownerOf(1), user);
        assertEq(hap.balanceOf(address(station)), PRICE);
    }

    function test_GiftFailsWithoutPayerAllowanceEvenIfRecipientApproves() public {
        station.updateAvailableClaim(true);
        hap.mint(recipient, PRICE);
        vm.prank(recipient);
        hap.approve(address(station), type(uint256).max);
        vm.prank(user);
        hap.approve(address(station), 0);
        vm.expectRevert();
        vm.prank(user);
        station.mintNFT_to(2, recipient);
        assertEq(frames.totalSupply(), 0);
        assertEq(hap.balanceOf(recipient), PRICE);
        assertEq(hap.balanceOf(user), 1_000 ether);
        assertEq(hap.balanceOf(address(station)), 0);
    }

    function test_RecipientCanReceiveAgainAfterTransferAndHoldDifferentTypes() public {
        station.updateAvailableClaim(true);
        vm.prank(user);
        station.mintNFT_to(2, recipient);
        vm.prank(recipient);
        frames.transferFrom(recipient, newOwner, 1);
        vm.startPrank(user);
        station.mintNFT_to(2, recipient);
        station.mintNFT_to(10, recipient);
        vm.stopPrank();
        assertEq(frames.ownerOf(1), newOwner);
        assertEq(frames.ownerOf(2), recipient);
        assertTrue(frames.hasFrame(recipient, 2));
        assertTrue(frames.hasFrame(recipient, 10));
        assertEq(frames.balanceOf(recipient), 2);
        assertEq(hap.balanceOf(address(station)), PRICE * 3);
    }

    function test_AdminFunctionsAreOwnerOnly() public {
        vm.startPrank(user);
        vm.expectRevert(); station.initializeFrames();
        vm.expectRevert(); station.updateAvailableClaim(true);
        vm.expectRevert(); station.updateNFTPrice(1);
        vm.expectRevert(); station.proposeNFTContractOwnership(newOwner);
        vm.expectRevert(); station.claimFee(0);
        vm.stopPrank();
    }

    function test_ClaimFeeAndTwoStepFramesOwnershipTransfer() public {
        station.updateAvailableClaim(true);
        vm.prank(user); station.mintNFT_to(1, user);
        station.claimFee(PRICE);
        assertEq(hap.balanceOf(address(station)), 0);
        station.proposeNFTContractOwnership(newOwner);
        vm.prank(user);
        vm.expectRevert("Not the pending owner"); station.acceptNFTContractOwnership();
        vm.prank(newOwner); station.acceptNFTContractOwnership();
        assertEq(frames.owner(), newOwner);
        assertEq(station.pendingNFTContractOwner(), address(0));
    }
}
