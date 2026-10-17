// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {HeroArenaMiningFactoryV1} from "./HeroArenaMiningFactoryV1.sol";
import {
    HeroArenaMiningFactoryV3,
    IHeroArenaMiningFactoryMigration
} from "./HeroArenaMiningFactoryV3.sol";
import {HeroArenaMiningFactoryV2, IHeroArenaMiningFactoryMigration as V2Migration} from "./HeroArenaMiningFactoryV2.sol";
import {HeroArenaAvatars} from "./HeroArenaAvatars.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract HeroArenaMiningFactoryV3Test is Test {
    uint256 private constant NFT_PRICE = 100 ether;

    MockERC20 private hapToken;
    HeroArenaMiningFactoryV1 private factoryV1;
    HeroArenaMiningFactoryV3 private factoryV3;
    HeroArenaMiningFactoryV2 private factoryV2;
    HeroArenaAvatars private avatars;

    address private user = makeAddr("user");
    address private nextAvatarOwner = makeAddr("nextAvatarOwner");
    address private nextFactoryOwner = makeAddr("nextFactoryOwner");

    function setUp() public {
        hapToken = new MockERC20();
        factoryV1 = new HeroArenaMiningFactoryV1(IERC20(address(hapToken)), NFT_PRICE);
        avatars = factoryV1.HeroArenaAvatarsSC();
        factoryV2 = new HeroArenaMiningFactoryV2(IERC20(address(hapToken)), avatars, NFT_PRICE);
        factoryV1.proposeNFTContractOwnership(address(factoryV2));
        factoryV2.acceptAvatarOwnershipFromFactory(V2Migration(address(factoryV1)));
        factoryV2.setAvatarJson();
        factoryV3 = new HeroArenaMiningFactoryV3(
            IERC20(address(hapToken)), avatars, NFT_PRICE
        );

        hapToken.mint(user, 1_000 ether);
        vm.prank(user);
        hapToken.approve(address(factoryV3), type(uint256).max);
    }

    function _migrateAndInitialize() private {
        factoryV2.proposeNFTContractOwnership(address(factoryV3));
        factoryV3.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV2))
        );
        factoryV3.setAvatarJson();
    }

    function test_ConstructorSetsConfigurationAndStartsDisabled() public view {
        assertEq(address(factoryV3.HapToken()), address(hapToken));
        assertEq(address(factoryV3.heroArenaAvatarsSC()), address(avatars));
        assertEq(address(factoryV3.HeroArenaAvatarsSC()), address(avatars));
        assertEq(factoryV3.nftPrice(), NFT_PRICE);
        assertFalse(factoryV3.availableClaim());
        assertFalse(factoryV3.avatarMetadataInitialized());
    }

    function test_ConstructorRejectsEoaHapToken() public {
        vm.expectRevert("HapToken must be a contract");
        new HeroArenaMiningFactoryV3(IERC20(user), avatars, NFT_PRICE);
    }

    function test_ConstructorRejectsEoaAvatarContract() public {
        vm.expectRevert("Avatars must be a contract");
        new HeroArenaMiningFactoryV3(
            IERC20(address(hapToken)), HeroArenaAvatars(user), NFT_PRICE
        );
    }

    function test_EnableClaimRevertsBeforeMigration() public {
        vm.expectRevert("V2 does not own Avatars");
        factoryV3.updateAvailableClaim(true);
    }

    function test_EnableClaimRevertsBeforeMetadataInitialization() public {
        factoryV2.proposeNFTContractOwnership(address(factoryV3));
        factoryV3.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV2))
        );

        vm.expectRevert("Avatar metadata not initialized");
        factoryV3.updateAvailableClaim(true);
    }

    function test_MigrationTransfersAvatarOwnershipAndEmitsEvent() public {
        factoryV2.proposeNFTContractOwnership(address(factoryV3));

        vm.expectEmit(true, true, false, false);
        emit HeroArenaMiningFactoryV3.AvatarOwnershipAccepted(
            address(factoryV2), address(factoryV3)
        );
        factoryV3.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV2))
        );

        assertEq(Ownable(address(avatars)).owner(), address(factoryV3));
        assertEq(factoryV2.pendingNFTContractOwner(), address(0));
    }

    function test_MigrationRejectsFactoryWithDifferentAvatarContract() public {
        HeroArenaMiningFactoryV1 otherV1 =
            new HeroArenaMiningFactoryV1(IERC20(address(hapToken)), NFT_PRICE);

        vm.expectRevert("Avatars mismatch");
        factoryV3.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(otherV1))
        );
    }

    function test_MigrationRequiresV3ToBePendingOwner() public {
        vm.expectRevert("Factory is not the pending Avatar owner");
        factoryV3.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV2))
        );
    }

    function test_GenericMigrationSupportsV3ToSuccessorFactory() public {
        _migrateAndInitialize();
        HeroArenaMiningFactoryV3 successor = new HeroArenaMiningFactoryV3(
            IERC20(address(hapToken)), avatars, NFT_PRICE
        );

        factoryV3.proposeNFTContractOwnership(address(successor));
        successor.acceptAvatarOwnershipFromFactory(
            IHeroArenaMiningFactoryMigration(address(factoryV3))
        );

        assertEq(Ownable(address(avatars)).owner(), address(successor));
        assertEq(factoryV3.pendingNFTContractOwner(), address(0));
    }

    function test_SetAvatarJsonInitializesNewMetadataOnlyOnce() public {
        _migrateAndInitialize();

        uint8[] memory ids = new uint8[](4);
        ids[0] = 60;
        ids[1] = 71;
        ids[2] = 108;
        ids[3] = 119;
        (string[] memory names, uint256[] memory timestamps) =
            avatars.getAvatarNameAndCreatedTimestampBatch(ids);

        assertEq(names[0], "Paladin_v0");
        assertEq(names[1], "Engineer_v5");
        assertEq(names[2], "Witch_v0");
        assertEq(names[3], "Chieftain_v5");
        assertGt(timestamps[0], 0);
        assertTrue(factoryV3.avatarMetadataInitialized());

        vm.expectRevert("Avatar metadata already initialized");
        factoryV3.setAvatarJson();
    }

    function test_MintAcceptsBoundaryIdsAndCollectsExactPrice() public {
        _migrateAndInitialize();
        factoryV3.updateAvailableClaim(true);

        vm.startPrank(user);
        factoryV3.mintNFT(0, NFT_PRICE);
        factoryV3.mintNFT(119, NFT_PRICE);
        vm.stopPrank();

        assertEq(avatars.balanceOf(user), 2);
        assertEq(avatars.avatarCount(0), 1);
        assertEq(avatars.avatarCount(119), 1);
        assertEq(hapToken.balanceOf(address(factoryV3)), NFT_PRICE * 2);
    }

    function test_MintRejectsIdAtUpperBoundary() public {
        _migrateAndInitialize();
        factoryV3.updateAvailableClaim(true);

        vm.expectRevert("Input avatarId unavailable");
        vm.prank(user);
        factoryV3.mintNFT(120, NFT_PRICE);
    }

    function test_MintHonorsCallerMaximumPrice() public {
        _migrateAndInitialize();
        factoryV3.updateAvailableClaim(true);
        factoryV3.updateNFTPrice(NFT_PRICE + 1);

        vm.prank(user);
        vm.expectRevert("Price exceeds maximum");
        factoryV3.mintNFT(30, NFT_PRICE);
    }

    function test_OnlyOwnerCanInitializeOrEnableClaim() public {
        vm.startPrank(user);
        vm.expectRevert();
        factoryV3.setAvatarJson();
        vm.expectRevert();
        factoryV3.updateAvailableClaim(true);
        vm.stopPrank();
    }

    function test_AvatarOwnershipCanBeTransferredAgain() public {
        _migrateAndInitialize();
        factoryV3.proposeNFTContractOwnership(nextAvatarOwner);

        vm.prank(nextAvatarOwner);
        factoryV3.acceptNFTContractOwnership();

        assertEq(Ownable(address(avatars)).owner(), nextAvatarOwner);
        assertEq(factoryV3.pendingNFTContractOwner(), address(0));

        vm.prank(user);
        vm.expectRevert("V3 does not own Avatars");
        factoryV3.mintNFT(30, NFT_PRICE);
    }

    function test_FactoryOwnershipTransferClearsPendingAvatarOwner() public {
        _migrateAndInitialize();
        factoryV3.proposeNFTContractOwnership(nextAvatarOwner);
        factoryV3.transferOwnership(nextFactoryOwner);

        assertEq(factoryV3.pendingNFTContractOwner(), address(0));
        assertEq(factoryV3.owner(), nextFactoryOwner);
    }

    function test_ClaimFeeTransfersHapToFactoryOwner() public {
        _migrateAndInitialize();
        factoryV3.updateAvailableClaim(true);
        vm.prank(user);
        factoryV3.mintNFT(30, NFT_PRICE);

        uint256 beforeBalance = hapToken.balanceOf(address(this));
        factoryV3.claimFee(NFT_PRICE);
        assertEq(hapToken.balanceOf(address(this)), beforeBalance + NFT_PRICE);
        assertEq(hapToken.balanceOf(address(factoryV3)), 0);
    }

    function test_MetadataPreservesAllExistingNamesAndTimestamps() public {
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

    function test_AllSixtyNewMetadataEntriesMatchExpectedNames() public {
        _migrateAndInitialize();
        string[10] memory classes = ["Paladin", "Engineer", "Grenadier", "Gunner", "Annihilator", "Warrior", "AxeThrower", "Shaman", "Witch", "Chieftain"];
        uint8[] memory ids = new uint8[](60);
        for (uint8 i; i < 60; i++) ids[i] = i + 60;
        (string[] memory names, uint256[] memory times) = avatars.getAvatarNameAndCreatedTimestampBatch(ids);
        for (uint256 i; i < 60; i++) {
            assertEq(names[i], string.concat(classes[i / 6], "_v", vm.toString(i % 6)));
            assertGt(times[i], 0);
        }
    }

    function test_MigrationPreservesExistingNftAndLeavesFeesInV2() public {
        factoryV2.updateAvailableClaim(true);
        vm.startPrank(user);
        hapToken.approve(address(factoryV2), type(uint256).max);
        factoryV2.mintNFT(59, NFT_PRICE);
        vm.stopPrank();
        _migrateAndInitialize();
        assertEq(avatars.ownerOf(1), user);
        assertEq(avatars.avatarCount(59), 1);
        assertEq(hapToken.balanceOf(address(factoryV2)), NFT_PRICE);
        assertEq(hapToken.balanceOf(address(factoryV3)), 0);
        vm.expectRevert("V2 does not own Avatars");
        vm.prank(user);
        factoryV2.mintNFT(59, NFT_PRICE);
        factoryV3.updateAvailableClaim(true);
        vm.prank(user);
        factoryV3.mintNFT(119, NFT_PRICE);
        assertEq(avatars.ownerOf(2), user);
    }

    function test_MintPaymentFailuresDoNotMintOrCharge() public {
        _migrateAndInitialize();
        factoryV3.updateAvailableClaim(true);
        vm.prank(user);
        hapToken.approve(address(factoryV3), 0);
        vm.expectRevert();
        vm.prank(user);
        factoryV3.mintNFT(60, NFT_PRICE);
        vm.prank(user);
        hapToken.approve(address(factoryV3), type(uint256).max);
        factoryV3.updateNFTPrice(1_001 ether);
        vm.expectRevert();
        vm.prank(user);
        factoryV3.mintNFT(60, type(uint256).max);
        assertEq(avatars.balanceOf(user), 0);
        assertEq(hapToken.balanceOf(user), 1_000 ether);
        assertEq(hapToken.balanceOf(address(factoryV3)), 0);
    }

    function test_DisablingClaimStopsMinting() public {
        _migrateAndInitialize();
        factoryV3.updateAvailableClaim(true);
        factoryV3.updateAvailableClaim(false);
        vm.expectRevert("Cannot claim");
        vm.prank(user);
        factoryV3.mintNFT(60, NFT_PRICE);
    }

    function test_CancelProposalPreventsAcceptance() public {
        _migrateAndInitialize();
        factoryV3.proposeNFTContractOwnership(nextAvatarOwner);
        factoryV3.cancelNFTContractOwnership();
        assertEq(factoryV3.pendingNFTContractOwner(), address(0));
        vm.expectRevert("Not the pending owner");
        vm.prank(nextAvatarOwner);
        factoryV3.acceptNFTContractOwnership();
    }

    function test_OnlyOwnerCanMigrateChangePriceProposeAndWithdraw() public {
        vm.startPrank(user);
        vm.expectRevert();
        factoryV3.acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration(address(factoryV2)));
        vm.expectRevert();
        factoryV3.updateNFTPrice(0);
        vm.expectRevert();
        factoryV3.proposeNFTContractOwnership(user);
        vm.expectRevert();
        factoryV3.claimFee(0);
        vm.stopPrank();
    }
}
