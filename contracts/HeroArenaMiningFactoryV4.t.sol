// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {HeroArenaMiningFactoryV3, IHeroArenaMiningFactoryMigration as V3Migration} from "./HeroArenaMiningFactoryV3.sol";
import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {HeroArenaMiningFactoryV1} from "./HeroArenaMiningFactoryV1.sol";
import {
    HeroArenaMiningFactoryV4,
    IHeroArenaMiningFactoryMigration
} from "./HeroArenaMiningFactoryV4.sol";
import {HeroArenaMiningFactoryV2, IHeroArenaMiningFactoryMigration as V2Migration} from "./HeroArenaMiningFactoryV2.sol";
import {HeroArenaAvatars} from "./HeroArenaAvatars.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract HeroArenaMiningFactoryV4Test is Test {
    uint256 private constant NFT_PRICE = 100 ether;

    MockERC20 private paymentToken;
    HeroArenaMiningFactoryV1 private factoryV1;
    HeroArenaMiningFactoryV4 private factoryV4;
    HeroArenaMiningFactoryV2 private factoryV2;
    HeroArenaAvatars private avatars;

    address private user = makeAddr("user");
    address private nextAvatarOwner = makeAddr("nextAvatarOwner");
    address private nextFactoryOwner = makeAddr("nextFactoryOwner");

    function setUp() public {
        paymentToken = new MockERC20();
        factoryV1 = new HeroArenaMiningFactoryV1(IERC20(address(paymentToken)), NFT_PRICE);
        avatars = factoryV1.HeroArenaAvatarsSC();
        factoryV2 = new HeroArenaMiningFactoryV2(IERC20(address(paymentToken)), avatars, NFT_PRICE);
        factoryV1.proposeNFTContractOwnership(address(factoryV2));
        factoryV2.acceptAvatarOwnershipFromFactory(V2Migration(address(factoryV1)));
        factoryV2.setAvatarJson();
        factoryV4 = new HeroArenaMiningFactoryV4(
            IERC20(address(paymentToken)), avatars, NFT_PRICE
        );

        paymentToken.mint(user, 1_000 ether);
        vm.prank(user);
        paymentToken.approve(address(factoryV4), type(uint256).max);
    }

    function _migrateAndInitialize() private {
        factoryV2.proposeNFTContractOwnership(address(factoryV4));
        factoryV4.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV2))
        );
        factoryV4.setAvatarJson();
    }

    function test_ConstructorSetsConfigurationAndStartsDisabled() public view {
        assertEq(address(factoryV4.PaymentToken()), address(paymentToken));
        assertEq(address(factoryV4.heroArenaAvatarsSC()), address(avatars));
        assertEq(address(factoryV4.HeroArenaAvatarsSC()), address(avatars));
        assertEq(factoryV4.nftPrice(), NFT_PRICE);
        assertFalse(factoryV4.availableClaim());
        assertFalse(factoryV4.avatarMetadataInitialized());
    }

    function test_ConstructorRejectsEoaPaymentToken() public {
        vm.expectRevert("PaymentToken must be a contract");
        new HeroArenaMiningFactoryV4(IERC20(user), avatars, NFT_PRICE);
    }

    function test_ConstructorRejectsEoaAvatarContract() public {
        vm.expectRevert("Avatars must be a contract");
        new HeroArenaMiningFactoryV4(
            IERC20(address(paymentToken)), HeroArenaAvatars(user), NFT_PRICE
        );
    }

    function test_EnableClaimRevertsBeforeMigration() public {
        vm.expectRevert("V2 does not own Avatars");
        factoryV4.updateAvailableClaim(true);
    }

    function test_EnableClaimRevertsBeforeMetadataInitialization() public {
        HeroArenaMiningFactoryV4 production = new HeroArenaMiningFactoryV4(
            IERC20(address(paymentToken)), avatars, NFT_PRICE
        );
        factoryV2.proposeNFTContractOwnership(address(production));
        production.acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration(address(factoryV2)));
        vm.expectRevert("Avatar metadata not initialized");
        production.updateAvailableClaim(true);
        assertFalse(production.avatarMetadataInitialized());
    }

    function test_SetAvatarJsonEnablesClaimAndRejectsRepeatedInitialization() public {
        _migrateAndInitialize();
        assertTrue(factoryV4.avatarMetadataInitialized());
        factoryV4.updateAvailableClaim(true);
        assertTrue(factoryV4.availableClaim());
        vm.expectRevert("Avatar metadata already initialized");
        factoryV4.setAvatarJson();
    }

    function test_SetAvatarJsonRequiresAvatarOwnership() public {
        vm.expectRevert("V4 does not own Avatars");
        factoryV4.setAvatarJson();
        assertFalse(factoryV4.avatarMetadataInitialized());
    }

    function test_MigrationTransfersAvatarOwnershipAndEmitsEvent() public {
        factoryV2.proposeNFTContractOwnership(address(factoryV4));

        vm.expectEmit(true, true, false, false);
        emit HeroArenaMiningFactoryV4.AvatarOwnershipAccepted(
            address(factoryV2), address(factoryV4)
        );
        factoryV4.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV2))
        );

        assertEq(Ownable(address(avatars)).owner(), address(factoryV4));
        assertEq(factoryV2.pendingNFTContractOwner(), address(0));
    }

    function test_MigrationRejectsFactoryWithDifferentAvatarContract() public {
        HeroArenaMiningFactoryV1 otherV1 =
            new HeroArenaMiningFactoryV1(IERC20(address(paymentToken)), NFT_PRICE);

        vm.expectRevert("Avatars mismatch");
        factoryV4.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(otherV1))
        );
    }

    function test_MigrationRequiresV4ToBePendingOwner() public {
        vm.expectRevert("Factory is not the pending Avatar owner");
        factoryV4.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV2))
        );
    }

    function test_GenericMigrationSupportsV4ToSuccessorFactory() public {
        _migrateAndInitialize();
        HeroArenaMiningFactoryV4 successor = new HeroArenaMiningFactoryV4(
            IERC20(address(paymentToken)), avatars, NFT_PRICE
        );

        factoryV4.proposeNFTContractOwnership(address(successor));
        successor.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV4))
        );

        assertEq(Ownable(address(avatars)).owner(), address(successor));
        assertEq(factoryV4.pendingNFTContractOwner(), address(0));
    }

    function test_MintAcceptsBoundaryIdsAndCollectsExactPrice() public {
        _migrateAndInitialize();
        factoryV4.updateAvailableClaim(true);

        vm.startPrank(user);
        factoryV4.mintNFT(0, NFT_PRICE);
        factoryV4.mintNFT(119, NFT_PRICE);
        vm.stopPrank();

        assertEq(avatars.balanceOf(user), 2);
        assertEq(avatars.avatarCount(0), 1);
        assertEq(avatars.avatarCount(119), 1);
        assertEq(paymentToken.balanceOf(address(factoryV4)), NFT_PRICE * 2);
    }

    function test_MintRejectsIdAtUpperBoundary() public {
        _migrateAndInitialize();
        factoryV4.updateAvailableClaim(true);

        vm.expectRevert("Input avatarId unavailable");
        vm.prank(user);
        factoryV4.mintNFT(120, NFT_PRICE);
    }

    function test_MintHonorsCallerMaximumPrice() public {
        _migrateAndInitialize();
        factoryV4.updateAvailableClaim(true);
        factoryV4.updateNFTPrice(NFT_PRICE + 1);

        vm.prank(user);
        vm.expectRevert("Price exceeds maximum");
        factoryV4.mintNFT(30, NFT_PRICE);
    }

    function test_OnlyOwnerCanInitializeOrEnableClaim() public {
        vm.startPrank(user);
        vm.expectRevert();
        factoryV4.setAvatarJson();
        vm.expectRevert();
        factoryV4.updateAvailableClaim(true);
        vm.stopPrank();
    }

    function test_AvatarOwnershipCanBeTransferredAgain() public {
        _migrateAndInitialize();
        factoryV4.proposeNFTContractOwnership(nextAvatarOwner);

        vm.prank(nextAvatarOwner);
        factoryV4.acceptNFTContractOwnership();

        assertEq(Ownable(address(avatars)).owner(), nextAvatarOwner);
        assertEq(factoryV4.pendingNFTContractOwner(), address(0));

        vm.prank(user);
        vm.expectRevert("V4 does not own Avatars");
        factoryV4.mintNFT(30, NFT_PRICE);
    }

    function test_FactoryOwnershipTransferClearsPendingAvatarOwner() public {
        _migrateAndInitialize();
        factoryV4.proposeNFTContractOwnership(nextAvatarOwner);
        factoryV4.transferOwnership(nextFactoryOwner);

        assertEq(factoryV4.pendingNFTContractOwner(), address(0));
        assertEq(factoryV4.owner(), nextFactoryOwner);
    }

    function test_ClaimFeeTransfersPaymentToFactoryOwner() public {
        _migrateAndInitialize();
        factoryV4.updateAvailableClaim(true);
        vm.prank(user);
        factoryV4.mintNFT(30, NFT_PRICE);

        uint256 beforeBalance = paymentToken.balanceOf(address(this));
        factoryV4.claimFee(NFT_PRICE);
        assertEq(paymentToken.balanceOf(address(this)), beforeBalance + NFT_PRICE);
        assertEq(paymentToken.balanceOf(address(factoryV4)), 0);
    }

    function test_MigrationPreservesExistingMetadata() public {
        uint8[] memory ids = new uint8[](60);
        for (uint8 i; i < 60; i++) ids[i] = i;
        (string[] memory beforeNames, uint256[] memory beforeTimes) = avatars.getAvatarNameAndCreatedTimestampBatch(ids);
        vm.warp(block.timestamp + 1 days);
        _migrateAndInitialize();
        (string[] memory names, uint256[] memory times) = avatars.getAvatarNameAndCreatedTimestampBatch(ids);
        for (uint256 i; i < 60; i++) {
            assertEq(names[i], beforeNames[i]);
            assertEq(times[i], beforeTimes[i]);
        }
    }

    function test_MintPaymentFailuresDoNotMintOrCharge() public {
        _migrateAndInitialize();
        factoryV4.updateAvailableClaim(true);
        vm.prank(user);
        paymentToken.approve(address(factoryV4), 0);
        vm.expectRevert();
        vm.prank(user);
        factoryV4.mintNFT(60, NFT_PRICE);
        vm.prank(user);
        paymentToken.approve(address(factoryV4), type(uint256).max);
        factoryV4.updateNFTPrice(1_001 ether);
        vm.expectRevert();
        vm.prank(user);
        factoryV4.mintNFT(60, type(uint256).max);
        assertEq(avatars.balanceOf(user), 0);
        assertEq(paymentToken.balanceOf(user), 1_000 ether);
        assertEq(paymentToken.balanceOf(address(factoryV4)), 0);
    }

    function test_DisablingClaimStopsMinting() public {
        _migrateAndInitialize();
        factoryV4.updateAvailableClaim(true);
        factoryV4.updateAvailableClaim(false);
        vm.expectRevert("Cannot claim");
        vm.prank(user);
        factoryV4.mintNFT(60, NFT_PRICE);
    }

    function test_CancelProposalPreventsAcceptance() public {
        _migrateAndInitialize();
        factoryV4.proposeNFTContractOwnership(nextAvatarOwner);
        factoryV4.cancelNFTContractOwnership();
        assertEq(factoryV4.pendingNFTContractOwner(), address(0));
        vm.expectRevert("Not the pending owner");
        vm.prank(nextAvatarOwner);
        factoryV4.acceptNFTContractOwnership();
    }

    function test_OnlyOwnerCanMigrateChangePriceProposeAndWithdraw() public {
        vm.startPrank(user);
        vm.expectRevert();
        factoryV4.acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration(address(factoryV2)));
        vm.expectRevert();
        factoryV4.updateNFTPrice(0);
        vm.expectRevert();
        factoryV4.proposeNFTContractOwnership(user);
        vm.expectRevert();
        factoryV4.claimFee(0);
        vm.stopPrank();
    }
    function test_ConstructorRejectsZeroAddresses() public {
        vm.expectRevert("PaymentToken cannot be zero");
        new HeroArenaMiningFactoryV4(IERC20(address(0)), avatars, NFT_PRICE);
        vm.expectRevert("Avatars cannot be zero");
        new HeroArenaMiningFactoryV4(IERC20(address(paymentToken)), HeroArenaAvatars(address(0)), NFT_PRICE);
    }

    function test_MigrationRejectsZeroAndPreviousFactoryWithoutOwnership() public {
        vm.expectRevert("Previous factory cannot be zero");
        factoryV4.acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration(address(0)));
        vm.expectRevert("Previous factory does not own Avatars");
        factoryV4.acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration(address(factoryV1)));
    }

    function test_ProposalRejectsZeroAndUnapprovedAcceptance() public {
        _migrateAndInitialize();
        vm.expectRevert("New owner cannot be zero");
        factoryV4.proposeNFTContractOwnership(address(0));
        vm.expectRevert("No pending proposal");
        factoryV4.cancelNFTContractOwnership();
        factoryV4.proposeNFTContractOwnership(nextAvatarOwner);
        vm.expectRevert("Not the pending owner");
        vm.prank(user);
        factoryV4.acceptNFTContractOwnership();
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, user));
        vm.prank(user);
        factoryV4.cancelNFTContractOwnership();
    }

    function test_ClaimFeeEmitsEventAndRejectsOverdraw() public {
        paymentToken.mint(address(factoryV4), NFT_PRICE);
        vm.expectEmit(true, false, false, true);
        emit HeroArenaMiningFactoryV4.FeeClaimed(address(this), NFT_PRICE);
        factoryV4.claimFee(NFT_PRICE);
        vm.expectRevert();
        factoryV4.claimFee(1);
        assertEq(paymentToken.balanceOf(address(factoryV4)), 0);
    }

    function testFuzz_MintValidAvatarAtExactPrice(uint8 avatarId) public {
        avatarId = uint8(bound(avatarId, 0, 119));
        _migrateAndInitialize();
        factoryV4.updateAvailableClaim(true);
        vm.expectEmit(true, true, true, true);
        emit HeroArenaMiningFactoryV4.AvatarMinted(user, 1, avatarId);
        vm.prank(user);
        factoryV4.mintNFT(avatarId, NFT_PRICE);
        assertEq(avatars.ownerOf(1), user);
        assertEq(avatars.avatarCount(avatarId), 1);
        assertEq(paymentToken.balanceOf(user), 1_000 ether - NFT_PRICE);
    }

    function test_V3MigrationCanChangePaymentTokenAndPreserveNftsAndFees() public {
        MockERC20 oldToken = paymentToken;
        paymentToken = new MockERC20();
        factoryV4 = new HeroArenaMiningFactoryV4(IERC20(address(paymentToken)), avatars, NFT_PRICE);
        paymentToken.mint(user, 1_000 ether);
        vm.prank(user);
        paymentToken.approve(address(factoryV4), type(uint256).max);
        HeroArenaMiningFactoryV3 previous = new HeroArenaMiningFactoryV3(IERC20(address(oldToken)), avatars, NFT_PRICE);
        factoryV2.proposeNFTContractOwnership(address(previous));
        previous.acceptAvatarOwnershipFromFactory(V3Migration(address(factoryV2)));
        previous.setAvatarJson();
        previous.updateAvailableClaim(true);
        oldToken.mint(user, NFT_PRICE);
        vm.startPrank(user);
        oldToken.approve(address(previous), NFT_PRICE);
        previous.mintNFT(119, NFT_PRICE);
        vm.stopPrank();
        previous.proposeNFTContractOwnership(address(factoryV4));
        factoryV4.acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration(address(previous)));
        assertEq(avatars.ownerOf(1), user);
        assertEq(oldToken.balanceOf(address(previous)), NFT_PRICE);
        assertEq(address(factoryV4.PaymentToken()), address(paymentToken));
        uint8[] memory ids = new uint8[](120);
        for (uint8 i; i < 120; i++) ids[i] = i;
        (string[] memory beforeNames, uint256[] memory beforeTimes) = avatars.getAvatarNameAndCreatedTimestampBatch(ids);
        vm.warp(block.timestamp + 1 days);
        factoryV4.setAvatarJson();
        (string[] memory names, uint256[] memory times) = avatars.getAvatarNameAndCreatedTimestampBatch(ids);
        for (uint256 i; i < 120; i++) {
            assertEq(names[i], beforeNames[i]);
            assertEq(times[i], beforeTimes[i]);
        }
        factoryV4.updateAvailableClaim(true);
        vm.prank(user);
        factoryV4.mintNFT(0, NFT_PRICE);
        assertEq(avatars.ownerOf(2), user);
        assertEq(paymentToken.balanceOf(address(factoryV4)), NFT_PRICE);
        assertEq(oldToken.balanceOf(address(factoryV4)), 0);
        vm.expectRevert("V3 does not own Avatars");
        vm.prank(user);
        previous.mintNFT(0, NFT_PRICE);
    }

}
