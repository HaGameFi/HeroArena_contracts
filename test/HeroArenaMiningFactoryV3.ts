import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { network } from "hardhat";
import { maxUint256, zeroAddress } from "viem";

const NFT_PRICE = 100n * 10n ** 18n;

describe("HeroArenaMiningFactoryV3", async function () {
  const { viem, networkHelpers } = await network.connect();
  const [ownerClient, userClient, nextOwnerClient] = await viem.getWalletClients();
  const publicClient = await viem.getPublicClient();

  const owner = ownerClient.account.address;
  const user = userClient.account.address;
  const nextOwner = nextOwnerClient.account.address;

  async function deploy() {
    const hapToken = await viem.deployContract("MockERC20");
    const factoryV1 = await viem.deployContract("HeroArenaMiningFactoryV1", [
      hapToken.address,
      NFT_PRICE,
    ]);
    const avatarsAddress = await factoryV1.read.HeroArenaAvatarsSC();
    const avatars = await viem.getContractAt("HeroArenaAvatars", avatarsAddress);
    const factoryV2 = await viem.deployContract("HeroArenaMiningFactoryV2", [hapToken.address, avatars.address, NFT_PRICE]);
    await factoryV1.write.proposeNFTContractOwnership([factoryV2.address]);
    await factoryV2.write.acceptAvatarOwnershipFromFactory([factoryV1.address]);
    await factoryV2.write.setAvatarJson();
    const factoryV3 = await viem.deployContract("HeroArenaMiningFactoryV3", [
      hapToken.address,
      avatars.address,
      NFT_PRICE,
    ]);

    await hapToken.write.mint([user, 1_000n * 10n ** 18n]);
    await hapToken.write.approve([factoryV3.address, maxUint256], {
      account: userClient.account,
    });

    return { hapToken, factoryV1, factoryV2, factoryV3, avatars };
  }

  async function migrateAndInitialize(
    deployment: Awaited<ReturnType<typeof deploy>>,
  ) {
    const { factoryV2, factoryV3 } = deployment;
    await factoryV2.write.proposeNFTContractOwnership([factoryV3.address]);
    await factoryV3.write.acceptAvatarOwnershipFromFactory([factoryV2.address]);
    await factoryV3.write.setAvatarJson();
  }

  it("stores the immutable configuration and starts disabled", async function () {
    const { hapToken, factoryV3, avatars } = await deploy();
    assert.equal((await factoryV3.read.HapToken()).toLowerCase(), hapToken.address.toLowerCase());
    assert.equal(
      (await factoryV3.read.heroArenaAvatarsSC()).toLowerCase(),
      avatars.address.toLowerCase(),
    );
    assert.equal(
      (await factoryV3.read.HeroArenaAvatarsSC()).toLowerCase(),
      avatars.address.toLowerCase(),
    );
    assert.equal(await factoryV3.read.nftPrice(), NFT_PRICE);
    assert.equal(await factoryV3.read.availableClaim(), false);
    assert.equal(await factoryV3.read.avatarMetadataInitialized(), false);
  });

  it("rejects an EOA as the HAP token", async function () {
    const factoryV1 = await viem.deployContract("HeroArenaMiningFactoryV1", [
      (await viem.deployContract("MockERC20")).address,
      NFT_PRICE,
    ]);
    const avatarsAddress = await factoryV1.read.HeroArenaAvatarsSC();

    await assert.rejects(
      viem.deployContract("HeroArenaMiningFactoryV3", [user, avatarsAddress, NFT_PRICE]),
      /HapToken must be a contract/,
    );
  });

  it("rejects an EOA as the avatar contract", async function () {
    const hapToken = await viem.deployContract("MockERC20");
    await assert.rejects(
      viem.deployContract("HeroArenaMiningFactoryV3", [hapToken.address, user, NFT_PRICE]),
      /Avatars must be a contract/,
    );
  });

  it("cannot enable claiming before migration", async function () {
    const { factoryV3 } = await deploy();
    await assert.rejects(
      factoryV3.write.updateAvailableClaim([true]),
      /V2 does not own Avatars/,
    );
  });

  it("cannot enable claiming before metadata initialization", async function () {
    const { factoryV2, factoryV3 } = await deploy();
    await factoryV2.write.proposeNFTContractOwnership([factoryV3.address]);
    await factoryV3.write.acceptAvatarOwnershipFromFactory([factoryV2.address]);
    await assert.rejects(
      factoryV3.write.updateAvailableClaim([true]),
      /Avatar metadata not initialized/,
    );
  });

  it("migrates the existing avatar contract from V2", async function () {
    const { factoryV2, factoryV3, avatars } = await deploy();
    await factoryV2.write.proposeNFTContractOwnership([factoryV3.address]);
    const hash = await factoryV3.write.acceptAvatarOwnershipFromFactory([factoryV2.address]);
    const receipt = await publicClient.getTransactionReceipt({ hash });

    assert.equal(receipt.status, "success");
    assert.equal((await avatars.read.owner()).toLowerCase(), factoryV3.address.toLowerCase());
    assert.equal(await factoryV2.read.pendingNFTContractOwner(), zeroAddress);
  });

  it("rejects migration until V3 is the pending avatar owner", async function () {
    const { factoryV2, factoryV3 } = await deploy();
    await assert.rejects(
      factoryV3.write.acceptAvatarOwnershipFromFactory([factoryV2.address]),
      /Factory is not the pending Avatar owner/,
    );
  });

  it("uses the generic migration interface for V3 to a successor", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    const successor = await viem.deployContract("HeroArenaMiningFactoryV3", [
      deployment.hapToken.address,
      deployment.avatars.address,
      NFT_PRICE,
    ]);

    await deployment.factoryV3.write.proposeNFTContractOwnership([successor.address]);
    await successor.write.acceptAvatarOwnershipFromFactory([deployment.factoryV3.address]);

    assert.equal(
      (await deployment.avatars.read.owner()).toLowerCase(),
      successor.address.toLowerCase(),
    );
    assert.equal(await deployment.factoryV3.read.pendingNFTContractOwner(), zeroAddress);
  });

  it("rejects a V1 factory with a different avatar contract", async function () {
    const deployment = await deploy();
    const otherV1 = await viem.deployContract("HeroArenaMiningFactoryV1", [
      deployment.hapToken.address,
      NFT_PRICE,
    ]);
    await assert.rejects(
      deployment.factoryV3.write.acceptAvatarOwnershipFromFactory([otherV1.address]),
      /Avatars mismatch/,
    );
  });

  it("initializes metadata for IDs 60 through 119 exactly once", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    const [names, timestamps] =
      await deployment.avatars.read.getAvatarNameAndCreatedTimestampBatch([[60, 71, 108, 119]]);

    assert.deepEqual(names, ["Paladin_v0", "Engineer_v5", "Witch_v0", "Chieftain_v5"]);
    assert.ok(timestamps.every((timestamp) => timestamp > 0n));
    assert.equal(await deployment.factoryV3.read.avatarMetadataInitialized(), true);
    await assert.rejects(
      deployment.factoryV3.write.setAvatarJson(),
      /Avatar metadata already initialized/,
    );
  });

  it("mints both boundary IDs and collects HAP", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV3.write.updateAvailableClaim([true]);
    await deployment.factoryV3.write.mintNFT([0, NFT_PRICE], { account: userClient.account });
    await deployment.factoryV3.write.mintNFT([119, NFT_PRICE], { account: userClient.account });

    assert.equal(await deployment.avatars.read.balanceOf([user]), 2n);
    assert.equal(await deployment.avatars.read.avatarCount([0]), 1n);
    assert.equal(await deployment.avatars.read.avatarCount([119]), 1n);
    assert.equal(
      await deployment.hapToken.read.balanceOf([deployment.factoryV3.address]),
      NFT_PRICE * 2n,
    );
  });

  it("rejects the first avatar ID above the supported range", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV3.write.updateAvailableClaim([true]);
    await assert.rejects(
      deployment.factoryV3.write.mintNFT([120, NFT_PRICE], { account: userClient.account }),
      /Input avatarId unavailable/,
    );
  });

  it("enforces the caller's maximum price", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV3.write.updateAvailableClaim([true]);
    await deployment.factoryV3.write.updateNFTPrice([NFT_PRICE + 1n]);
    await assert.rejects(
      deployment.factoryV3.write.mintNFT([30, NFT_PRICE], { account: userClient.account }),
      /Price exceeds maximum/,
    );
  });

  it("transfers avatar ownership through the two-step flow", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV3.write.proposeNFTContractOwnership([nextOwner]);
    await deployment.factoryV3.write.acceptNFTContractOwnership([], {
      account: nextOwnerClient.account,
    });

    assert.equal((await deployment.avatars.read.owner()).toLowerCase(), nextOwner.toLowerCase());
    assert.equal(await deployment.factoryV3.read.pendingNFTContractOwner(), zeroAddress);
    await assert.rejects(
      deployment.factoryV3.write.mintNFT([30, NFT_PRICE], { account: userClient.account }),
      /V3 does not own Avatars/,
    );
  });

  it("clears a pending avatar owner when factory ownership changes", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV3.write.proposeNFTContractOwnership([nextOwner]);
    await deployment.factoryV3.write.transferOwnership([nextOwner]);

    assert.equal(await deployment.factoryV3.read.pendingNFTContractOwner(), zeroAddress);
    assert.equal((await deployment.factoryV3.read.owner()).toLowerCase(), nextOwner.toLowerCase());
  });

  it("allows only the factory owner to withdraw collected fees", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV3.write.updateAvailableClaim([true]);
    await deployment.factoryV3.write.mintNFT([30, NFT_PRICE], { account: userClient.account });

    await assert.rejects(
      deployment.factoryV3.write.claimFee([NFT_PRICE], { account: userClient.account }),
      /OwnableUnauthorizedAccount/,
    );
    const before = await deployment.hapToken.read.balanceOf([owner]);
    await deployment.factoryV3.write.claimFee([NFT_PRICE]);
    assert.equal(await deployment.hapToken.read.balanceOf([owner]), before + NFT_PRICE);
  });

  it("preserves every existing name and timestamp for IDs 0 through 59", async function () {
    const d = await deploy();
    const ids = Array.from({ length: 60 }, (_, i) => i);
    const before = await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]);
    await networkHelpers.time.increase(86400);
    await migrateAndInitialize(d);
    assert.deepEqual(await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]), before);
  });

  it("initializes all 60 new names with the expected class and variant", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    const classes = ["Paladin", "Engineer", "Grenadier", "Gunner", "Annihilator", "Warrior", "AxeThrower", "Shaman", "Witch", "Chieftain"];
    const ids = Array.from({ length: 60 }, (_, i) => i + 60);
    const [names, times] = await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]);
    assert.deepEqual(names, ids.map((_, i) => `${classes[Math.floor(i / 6)]}_v${i % 6}`));
    assert.ok(times.every(t => t > 0n));
  });

  it("preserves existing NFTs, leaves fees in V2, and continues token IDs", async function () {
    const d = await deploy();
    await d.factoryV2.write.updateAvailableClaim([true]);
    await d.hapToken.write.approve([d.factoryV2.address, maxUint256], { account: userClient.account });
    await d.factoryV2.write.mintNFT([59, NFT_PRICE], { account: userClient.account });
    await migrateAndInitialize(d);
    assert.equal((await d.avatars.read.ownerOf([1n])).toLowerCase(), user.toLowerCase());
    assert.equal(await d.hapToken.read.balanceOf([d.factoryV2.address]), NFT_PRICE);
    assert.equal(await d.hapToken.read.balanceOf([d.factoryV3.address]), 0n);
    await assert.rejects(d.factoryV2.write.mintNFT([59, NFT_PRICE], { account: userClient.account }), /V2 does not own Avatars/);
    await d.factoryV3.write.updateAvailableClaim([true]);
    await d.factoryV3.write.mintNFT([119, NFT_PRICE], { account: userClient.account });
    assert.deepEqual(await d.avatars.read.getAvatarIdBatch([[1n, 2n]]), [59, 119]);
  });

  it("does not mint or charge when allowance or balance is insufficient", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    await d.factoryV3.write.updateAvailableClaim([true]);
    await d.hapToken.write.approve([d.factoryV3.address, 0n], { account: userClient.account });
    await assert.rejects(d.factoryV3.write.mintNFT([60, NFT_PRICE], { account: userClient.account }), /ERC20InsufficientAllowance/);
    await d.hapToken.write.approve([d.factoryV3.address, maxUint256], { account: userClient.account });
    await d.factoryV3.write.updateNFTPrice([1001n * 10n ** 18n]);
    await assert.rejects(d.factoryV3.write.mintNFT([60, maxUint256], { account: userClient.account }), /ERC20InsufficientBalance/);
    assert.equal(await d.avatars.read.balanceOf([user]), 0n);
    assert.equal(await d.hapToken.read.balanceOf([user]), 1000n * 10n ** 18n);
    assert.equal(await d.hapToken.read.balanceOf([d.factoryV3.address]), 0n);
  });

  it("stops minting when claiming is disabled", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    await d.factoryV3.write.updateAvailableClaim([true]);
    await d.factoryV3.write.updateAvailableClaim([false]);
    await assert.rejects(d.factoryV3.write.mintNFT([60, NFT_PRICE], { account: userClient.account }), /Cannot claim/);
  });

  it("cancels a pending proposal and rejects its acceptance", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    await d.factoryV3.write.proposeNFTContractOwnership([nextOwner]);
    await d.factoryV3.write.cancelNFTContractOwnership();
    assert.equal(await d.factoryV3.read.pendingNFTContractOwner(), zeroAddress);
    await assert.rejects(d.factoryV3.write.acceptNFTContractOwnership([], { account: nextOwnerClient.account }), /Not the pending owner/);
  });

  it("rejects non-owner migration, initialization, enabling, pricing and proposals", async function () {
    const d = await deploy();
    const options = { account: userClient.account };
    await assert.rejects(d.factoryV3.write.acceptAvatarOwnershipFromFactory([d.factoryV2.address], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV3.write.setAvatarJson([], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV3.write.updateAvailableClaim([true], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV3.write.updateNFTPrice([0n], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV3.write.proposeNFTContractOwnership([user], options), /OwnableUnauthorizedAccount/);
  });
});
