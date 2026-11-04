import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { network } from "hardhat";
import { maxUint256, zeroAddress } from "viem";

const NFT_PRICE = 100n * 10n ** 18n;

describe("HeroArenaMiningFactoryV4", async function () {
  const { viem, networkHelpers } = await network.connect();
  const [ownerClient, userClient, nextOwnerClient] = await viem.getWalletClients();
  const publicClient = await viem.getPublicClient();

  const owner = ownerClient.account.address;
  const user = userClient.account.address;
  const nextOwner = nextOwnerClient.account.address;

  async function deploy() {
    const paymentToken = await viem.deployContract("MockERC20");
    const factoryV1 = await viem.deployContract("HeroArenaMiningFactoryV1", [
      paymentToken.address,
      NFT_PRICE,
    ]);
    const avatarsAddress = await factoryV1.read.HeroArenaAvatarsSC();
    const avatars = await viem.getContractAt("HeroArenaAvatars", avatarsAddress);
    const factoryV2 = await viem.deployContract("HeroArenaMiningFactoryV2", [paymentToken.address, avatars.address, NFT_PRICE]);
    await factoryV1.write.proposeNFTContractOwnership([factoryV2.address]);
    await factoryV2.write.acceptAvatarOwnershipFromFactory([factoryV1.address]);
    await factoryV2.write.setAvatarJson();
    const factoryV4 = await viem.deployContract("HeroArenaMiningFactoryV4", [
      paymentToken.address,
      avatars.address,
      NFT_PRICE,
    ]);

    await paymentToken.write.mint([user, 1_000n * 10n ** 18n]);
    await paymentToken.write.approve([factoryV4.address, maxUint256], {
      account: userClient.account,
    });

    return { paymentToken, factoryV1, factoryV2, factoryV4, avatars };
  }

  async function migrateAndInitialize(
    deployment: Awaited<ReturnType<typeof deploy>>,
  ) {
    const { factoryV2, factoryV4 } = deployment;
    await factoryV2.write.proposeNFTContractOwnership([factoryV4.address]);
    await factoryV4.write.acceptAvatarOwnershipFromFactory([factoryV2.address]);
    await factoryV4.write.setAvatarJson();
  }

  it("stores the immutable configuration and starts disabled", async function () {
    const { paymentToken, factoryV4, avatars } = await deploy();
    assert.equal((await factoryV4.read.PaymentToken()).toLowerCase(), paymentToken.address.toLowerCase());
    assert.equal(
      (await factoryV4.read.heroArenaAvatarsSC()).toLowerCase(),
      avatars.address.toLowerCase(),
    );
    assert.equal(
      (await factoryV4.read.HeroArenaAvatarsSC()).toLowerCase(),
      avatars.address.toLowerCase(),
    );
    assert.equal(await factoryV4.read.nftPrice(), NFT_PRICE);
    assert.equal(await factoryV4.read.availableClaim(), false);
    assert.equal(await factoryV4.read.avatarMetadataInitialized(), false);
  });

  it("rejects an EOA as PaymentToken", async function () {
    const factoryV1 = await viem.deployContract("HeroArenaMiningFactoryV1", [
      (await viem.deployContract("MockERC20")).address,
      NFT_PRICE,
    ]);
    const avatarsAddress = await factoryV1.read.HeroArenaAvatarsSC();

    await assert.rejects(
      viem.deployContract("HeroArenaMiningFactoryV4", [user, avatarsAddress, NFT_PRICE]),
      /PaymentToken must be a contract/,
    );
  });

  it("rejects an EOA as the avatar contract", async function () {
    const paymentToken = await viem.deployContract("MockERC20");
    await assert.rejects(
      viem.deployContract("HeroArenaMiningFactoryV4", [paymentToken.address, user, NFT_PRICE]),
      /Avatars must be a contract/,
    );
  });

  it("cannot enable claiming before migration", async function () {
    const { factoryV4 } = await deploy();
    await assert.rejects(
      factoryV4.write.updateAvailableClaim([true]),
      /V2 does not own Avatars/,
    );
  });

  it("cannot enable claiming before metadata initialization", async function () {
    const { factoryV2, factoryV4 } = await deploy();
    const production = await viem.deployContract("HeroArenaMiningFactoryV4", [
      await factoryV4.read.PaymentToken(), await factoryV4.read.HeroArenaAvatarsSC(), NFT_PRICE,
    ]);
    await factoryV2.write.proposeNFTContractOwnership([production.address]);
    await production.write.acceptAvatarOwnershipFromFactory([factoryV2.address]);
    await assert.rejects(
      production.write.updateAvailableClaim([true]),
      /Avatar metadata not initialized/,
    );
  });

  it("migrates the existing avatar contract from V2", async function () {
    const { factoryV2, factoryV4, avatars } = await deploy();
    await factoryV2.write.proposeNFTContractOwnership([factoryV4.address]);
    const hash = await factoryV4.write.acceptAvatarOwnershipFromFactory([factoryV2.address]);
    const receipt = await publicClient.getTransactionReceipt({ hash });

    assert.equal(receipt.status, "success");
    assert.equal((await avatars.read.owner()).toLowerCase(), factoryV4.address.toLowerCase());
    assert.equal(await factoryV2.read.pendingNFTContractOwner(), zeroAddress);
  });

  it("rejects migration until V4 is the pending avatar owner", async function () {
    const { factoryV2, factoryV4 } = await deploy();
    await assert.rejects(
      factoryV4.write.acceptAvatarOwnershipFromFactory([factoryV2.address]),
      /Factory is not the pending Avatar owner/,
    );
  });

  it("uses the generic migration interface for V4 to a successor", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    const successor = await viem.deployContract("HeroArenaMiningFactoryV4", [
      deployment.paymentToken.address,
      deployment.avatars.address,
      NFT_PRICE,
    ]);

    await deployment.factoryV4.write.proposeNFTContractOwnership([successor.address]);
    await successor.write.acceptAvatarOwnershipFromFactory([deployment.factoryV4.address]);

    assert.equal(
      (await deployment.avatars.read.owner()).toLowerCase(),
      successor.address.toLowerCase(),
    );
    assert.equal(await deployment.factoryV4.read.pendingNFTContractOwner(), zeroAddress);
  });

  it("rejects a V1 factory with a different avatar contract", async function () {
    const deployment = await deploy();
    const otherV1 = await viem.deployContract("HeroArenaMiningFactoryV1", [
      deployment.paymentToken.address,
      NFT_PRICE,
    ]);
    await assert.rejects(
      deployment.factoryV4.write.acceptAvatarOwnershipFromFactory([otherV1.address]),
      /Avatars mismatch/,
    );
  });

  it("mints both boundary IDs and collects PaymentToken", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV4.write.updateAvailableClaim([true]);
    await deployment.factoryV4.write.mintNFT([0, NFT_PRICE], { account: userClient.account });
    await deployment.factoryV4.write.mintNFT([119, NFT_PRICE], { account: userClient.account });

    assert.equal(await deployment.avatars.read.balanceOf([user]), 2n);
    assert.equal(await deployment.avatars.read.avatarCount([0]), 1n);
    assert.equal(await deployment.avatars.read.avatarCount([119]), 1n);
    assert.equal(
      await deployment.paymentToken.read.balanceOf([deployment.factoryV4.address]),
      NFT_PRICE * 2n,
    );
  });

  it("rejects the first avatar ID above the supported range", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV4.write.updateAvailableClaim([true]);
    await assert.rejects(
      deployment.factoryV4.write.mintNFT([120, NFT_PRICE], { account: userClient.account }),
      /Input avatarId unavailable/,
    );
  });

  it("enforces the caller's maximum price", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV4.write.updateAvailableClaim([true]);
    await deployment.factoryV4.write.updateNFTPrice([NFT_PRICE + 1n]);
    await assert.rejects(
      deployment.factoryV4.write.mintNFT([30, NFT_PRICE], { account: userClient.account }),
      /Price exceeds maximum/,
    );
  });

  it("transfers avatar ownership through the two-step flow", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV4.write.proposeNFTContractOwnership([nextOwner]);
    await deployment.factoryV4.write.acceptNFTContractOwnership([], {
      account: nextOwnerClient.account,
    });

    assert.equal((await deployment.avatars.read.owner()).toLowerCase(), nextOwner.toLowerCase());
    assert.equal(await deployment.factoryV4.read.pendingNFTContractOwner(), zeroAddress);
    await assert.rejects(
      deployment.factoryV4.write.mintNFT([30, NFT_PRICE], { account: userClient.account }),
      /V4 does not own Avatars/,
    );
  });

  it("clears a pending avatar owner when factory ownership changes", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV4.write.proposeNFTContractOwnership([nextOwner]);
    await deployment.factoryV4.write.transferOwnership([nextOwner]);

    assert.equal(await deployment.factoryV4.read.pendingNFTContractOwner(), zeroAddress);
    assert.equal((await deployment.factoryV4.read.owner()).toLowerCase(), nextOwner.toLowerCase());
  });

  it("allows only the factory owner to withdraw collected fees", async function () {
    const deployment = await deploy();
    await migrateAndInitialize(deployment);
    await deployment.factoryV4.write.updateAvailableClaim([true]);
    await deployment.factoryV4.write.mintNFT([30, NFT_PRICE], { account: userClient.account });

    await assert.rejects(
      deployment.factoryV4.write.claimFee([NFT_PRICE], { account: userClient.account }),
      /OwnableUnauthorizedAccount/,
    );
    const before = await deployment.paymentToken.read.balanceOf([owner]);
    await deployment.factoryV4.write.claimFee([NFT_PRICE]);
    assert.equal(await deployment.paymentToken.read.balanceOf([owner]), before + NFT_PRICE);
  });

  it("preserves every existing name and timestamp for IDs 0 through 59", async function () {
    const d = await deploy();
    const ids = Array.from({ length: 60 }, (_, i) => i);
    const before = await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]);
    await networkHelpers.time.increase(86400);
    await migrateAndInitialize(d);
    assert.deepEqual(await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]), before);
  });

  it("does not mint or charge when allowance or balance is insufficient", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    await d.factoryV4.write.updateAvailableClaim([true]);
    await d.paymentToken.write.approve([d.factoryV4.address, 0n], { account: userClient.account });
    await assert.rejects(d.factoryV4.write.mintNFT([60, NFT_PRICE], { account: userClient.account }), /ERC20InsufficientAllowance/);
    await d.paymentToken.write.approve([d.factoryV4.address, maxUint256], { account: userClient.account });
    await d.factoryV4.write.updateNFTPrice([1001n * 10n ** 18n]);
    await assert.rejects(d.factoryV4.write.mintNFT([60, maxUint256], { account: userClient.account }), /ERC20InsufficientBalance/);
    assert.equal(await d.avatars.read.balanceOf([user]), 0n);
    assert.equal(await d.paymentToken.read.balanceOf([user]), 1000n * 10n ** 18n);
    assert.equal(await d.paymentToken.read.balanceOf([d.factoryV4.address]), 0n);
  });

  it("stops minting when claiming is disabled", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    await d.factoryV4.write.updateAvailableClaim([true]);
    await d.factoryV4.write.updateAvailableClaim([false]);
    await assert.rejects(d.factoryV4.write.mintNFT([60, NFT_PRICE], { account: userClient.account }), /Cannot claim/);
  });

  it("cancels a pending proposal and rejects its acceptance", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    await d.factoryV4.write.proposeNFTContractOwnership([nextOwner]);
    await d.factoryV4.write.cancelNFTContractOwnership();
    assert.equal(await d.factoryV4.read.pendingNFTContractOwner(), zeroAddress);
    await assert.rejects(d.factoryV4.write.acceptNFTContractOwnership([], { account: nextOwnerClient.account }), /Not the pending owner/);
  });

  it("rejects non-owner migration, initialization, enabling, pricing and proposals", async function () {
    const d = await deploy();
    const options = { account: userClient.account };
    await assert.rejects(d.factoryV4.write.acceptAvatarOwnershipFromFactory([d.factoryV2.address], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV4.write.setAvatarJson([], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV4.write.updateAvailableClaim([true], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV4.write.updateNFTPrice([0n], options), /OwnableUnauthorizedAccount/);
    await assert.rejects(d.factoryV4.write.proposeNFTContractOwnership([user], options), /OwnableUnauthorizedAccount/);
  });
  it("rejects zero constructor addresses", async function () {
    const d = await deploy();
    await assert.rejects(viem.deployContract("HeroArenaMiningFactoryV4", [zeroAddress, d.avatars.address, NFT_PRICE]), /PaymentToken cannot be zero/);
    await assert.rejects(viem.deployContract("HeroArenaMiningFactoryV4", [d.paymentToken.address, zeroAddress, NFT_PRICE]), /Avatars cannot be zero/);
  });

  it("rejects zero migration and a previous factory that no longer owns avatars", async function () {
    const d = await deploy();
    await assert.rejects(d.factoryV4.write.acceptAvatarOwnershipFromFactory([zeroAddress]), /Previous factory cannot be zero/);
    await assert.rejects(d.factoryV4.write.acceptAvatarOwnershipFromFactory([d.factoryV1.address]), /Previous factory does not own Avatars/);
  });

  it("rejects zero proposals, missing cancellation and unauthorized acceptance", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    await assert.rejects(d.factoryV4.write.proposeNFTContractOwnership([zeroAddress]), /New owner cannot be zero/);
    await assert.rejects(d.factoryV4.write.cancelNFTContractOwnership(), /No pending proposal/);
    await d.factoryV4.write.proposeNFTContractOwnership([nextOwner]);
    await assert.rejects(d.factoryV4.write.acceptNFTContractOwnership([], { account: userClient.account }), /Not the pending owner/);
    await assert.rejects(d.factoryV4.write.cancelNFTContractOwnership([], { account: userClient.account }), /OwnableUnauthorizedAccount/);
  });

  it("withdraws PaymentToken while leaving unrelated tokens untouched", async function () {
    const d = await deploy();
    const unrelatedToken = await viem.deployContract("MockERC20");
    await unrelatedToken.write.mint([d.factoryV4.address, NFT_PRICE]);
    await d.paymentToken.write.mint([d.factoryV4.address, NFT_PRICE]);
    const before = await d.paymentToken.read.balanceOf([owner]);
    const hash = await d.factoryV4.write.claimFee([NFT_PRICE]);
    await publicClient.waitForTransactionReceipt({ hash });
    const events = await d.factoryV4.getEvents.FeeClaimed();
    assert.equal(events.at(-1)?.args.amount, NFT_PRICE);
    assert.equal(await d.paymentToken.read.balanceOf([owner]), before + NFT_PRICE);
    assert.equal(await unrelatedToken.read.balanceOf([d.factoryV4.address]), NFT_PRICE);
    await assert.rejects(d.factoryV4.write.claimFee([1n]), /ERC20InsufficientBalance/);
  });

  it("migrates V3 NFTs while switching payment token and leaving old fees in V3", async function () {
    const d = await deploy();
    const oldToken = d.paymentToken;
    d.paymentToken = await viem.deployContract("MockERC20");
    d.factoryV4 = await viem.deployContract("HeroArenaMiningFactoryV4", [d.paymentToken.address, d.avatars.address, NFT_PRICE]);
    await d.paymentToken.write.mint([user, 1_000n * 10n ** 18n]);
    await d.paymentToken.write.approve([d.factoryV4.address, maxUint256], { account: userClient.account });
    const previous = await viem.deployContract("HeroArenaMiningFactoryV3", [oldToken.address, d.avatars.address, NFT_PRICE]);
    await d.factoryV2.write.proposeNFTContractOwnership([previous.address]);
    await previous.write.acceptAvatarOwnershipFromFactory([d.factoryV2.address]);
    await previous.write.setAvatarJson();
    await previous.write.updateAvailableClaim([true]);
    await oldToken.write.mint([user, NFT_PRICE]);
    await oldToken.write.approve([previous.address, NFT_PRICE], { account: userClient.account });
    await previous.write.mintNFT([119, NFT_PRICE], { account: userClient.account });
    const ids = Array.from({ length: 120 }, (_, i) => i);
    const metadata = await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]);
    await previous.write.proposeNFTContractOwnership([d.factoryV4.address]);
    await d.factoryV4.write.acceptAvatarOwnershipFromFactory([previous.address]);
    assert.deepEqual(await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]), metadata);
    assert.equal((await d.avatars.read.ownerOf([1n])).toLowerCase(), user.toLowerCase());
    assert.equal(await oldToken.read.balanceOf([previous.address]), NFT_PRICE);
    await networkHelpers.time.increase(86400);
    await d.factoryV4.write.setAvatarJson();
    assert.deepEqual(await d.avatars.read.getAvatarNameAndCreatedTimestampBatch([ids]), metadata);
    await d.factoryV4.write.updateAvailableClaim([true]);
    await d.factoryV4.write.mintNFT([0, NFT_PRICE], { account: userClient.account });
    assert.deepEqual(await d.avatars.read.getAvatarIdBatch([[1n, 2n]]), [119, 0]);
    assert.equal(await d.paymentToken.read.balanceOf([d.factoryV4.address]), NFT_PRICE);
    assert.equal(await oldToken.read.balanceOf([d.factoryV4.address]), 0n);
    await assert.rejects(previous.write.mintNFT([0, NFT_PRICE], { account: userClient.account }), /V3 does not own Avatars/);
  });

  it("initializes once and enables claiming on the real V4", async function () {
    const d = await deploy();
    await migrateAndInitialize(d);
    assert.equal(await d.factoryV4.read.avatarMetadataInitialized(), true);
    await d.factoryV4.write.updateAvailableClaim([true]);
    assert.equal(await d.factoryV4.read.availableClaim(), true);
    await assert.rejects(d.factoryV4.write.setAvatarJson(), /Avatar metadata already initialized/);
  });

  it("cannot initialize metadata before owning avatars", async function () {
    const d = await deploy();
    await assert.rejects(d.factoryV4.write.setAvatarJson(), /V4 does not own Avatars/);
    assert.equal(await d.factoryV4.read.avatarMetadataInitialized(), false);
  });

});
