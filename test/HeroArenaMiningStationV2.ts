import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { network } from "hardhat";
import { maxUint256, zeroAddress } from "viem";

const PRICE = 100n * 10n ** 18n;

describe("HeroArenaMiningStationV2", async function () {
  const { viem } = await network.connect();
  const [ownerClient, userClient, recipientClient, newOwnerClient] = await viem.getWalletClients();
  const user = userClient.account.address;
  const recipient = recipientClient.account.address;
  const newOwner = newOwnerClient.account.address;

  async function deploy() {
    const hap = await viem.deployContract("MockERC20");
    const frames = await viem.deployContract("HeroArenaFrames");
    const station = await viem.deployContract("HeroArenaMiningStationV2", [
      hap.address,
      frames.address,
      PRICE,
    ]);
    await frames.write.setFrameNameAndCreatedTimestamp([1, "Sapphire_v0"]);
    await frames.write.transferOwnership([station.address]);
    await station.write.initializeFrames();
    await hap.write.mint([user, 1_000n * 10n ** 18n]);
    await hap.write.approve([station.address, maxUint256], { account: userClient.account });
    return { hap, frames, station };
  }

  it("configures frame 1 after Station becomes Frames owner", async function () {
    const { hap, frames, station } = await deploy();
    assert.equal((await station.read.PaymentToken()).toLowerCase(), hap.address.toLowerCase());
    assert.equal((await station.read.heroArenaFramesSC()).toLowerCase(), frames.address.toLowerCase());
    assert.equal(await station.read.framesInitialized(), true);
    assert.equal((await frames.read.owner()).toLowerCase(), station.address.toLowerCase());
    const [names] = await frames.read.getFrameNameAndCreatedTimestampBatch([[1]]);
    assert.deepEqual(names, ["Sapphire_v0"]);
  });

  it("initializes S1 through S9 and sells all ten types including legacy frame 1", async function () {
    const { hap, frames, station } = await deploy();
    const ids = Array.from({ length: 9 }, (_, i) => i + 2);
    const [names, timestamps] = await frames.read.getFrameNameAndCreatedTimestampBatch([ids]);
    assert.deepEqual(names, ids.map((id) => `S${id - 1}`));
    assert.ok(timestamps.every((timestamp) => timestamp > 0n));
    await station.write.updateAvailableClaim([true]);
    for (const id of [1, ...ids]) {
      await station.write.mintNFT_to([id, user], { account: userClient.account });
      assert.equal(await frames.read.hasFrame([user, id]), true);
      assert.equal(await frames.read.frameCount([id]), 1n);
    }
    assert.equal(await frames.read.balanceOf([user]), 10n);
    assert.equal(await hap.read.balanceOf([station.address]), PRICE * 10n);
  });

  it("does not mint or collect fees when payment fails", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await hap.write.approve([station.address, 0n], { account: userClient.account });
    await assert.rejects(station.write.mintNFT_to([2, user], { account: userClient.account }), /ERC20InsufficientAllowance/);
    assert.equal(await frames.read.totalSupply(), 0n);
    assert.equal(await hap.read.balanceOf([station.address]), 0n);
    assert.equal(await hap.read.balanceOf([user]), PRICE * 10n);
  });

  it("rejects minting before initialization", async function () {
    const token = await viem.deployContract("MockERC20");
    const frames = await viem.deployContract("HeroArenaFrames");
    const station = await viem.deployContract("HeroArenaMiningStationV2", [token.address, frames.address, PRICE]);
    await station.write.updateAvailableClaim([true]);
    await assert.rejects(station.write.mintNFT_to([2, user], { account: userClient.account }), /Frames not initialized/);
  });

  it("deploys before ownership transfer and initializes exactly once", async function () {
    const hap = await viem.deployContract("MockERC20");
    const frames = await viem.deployContract("HeroArenaFrames");
    const station = await viem.deployContract("HeroArenaMiningStationV2", [hap.address, frames.address, PRICE]);
    await assert.rejects(station.write.initializeFrames(), /V1 is not Frames owner/);
    await frames.write.transferOwnership([station.address]);
    await station.write.initializeFrames();
    await assert.rejects(station.write.initializeFrames(), /Frames already initialized/);
  });

  it("mints frame 1 and collects the exact payment fee", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([1, user], { account: userClient.account });
    assert.equal(await frames.read.balanceOf([user]), 1n);
    assert.equal(await frames.read.frameCount([1]), 1n);
    assert.equal(await hap.read.balanceOf([station.address]), PRICE);
  });

  it("rejects disabled claims and frame ids outside the V2 range", async function () {
    const { station } = await deploy();
    await assert.rejects(station.write.mintNFT_to([1, user], { account: userClient.account }), /Cannot claim/);
    await station.write.updateAvailableClaim([true]);
    await assert.rejects(station.write.mintNFT_to([0, user], { account: userClient.account }), /Input frameId too low/);
    await assert.rejects(station.write.mintNFT_to([11, user], { account: userClient.account }), /Input frameId unavailable/);
  });

  it("prevents buying frame 1 twice while it is owned", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([1, user], { account: userClient.account });
    await assert.rejects(station.write.mintNFT_to([1, user], { account: userClient.account }), /Frame already owned/);
    assert.equal(await frames.read.balanceOf([user]), 1n);
    assert.equal(await hap.read.balanceOf([station.address]), PRICE);
  });

  it("allows buying frame 1 again after transfer", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([1, user], { account: userClient.account });
    await frames.write.transferFrom([user, recipient, 1n], { account: userClient.account });
    await station.write.mintNFT_to([1, user], { account: userClient.account });
    assert.equal(await frames.read.hasFrame([user, 1]), true);
    assert.equal(await frames.read.hasFrame([recipient, 1]), true);
    assert.equal(await hap.read.balanceOf([station.address]), PRICE * 2n);
  });

  it("charges the caller and mints to the recipient without recipient approval", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([2, recipient], { account: userClient.account });
    assert.equal((await frames.read.ownerOf([1n])).toLowerCase(), recipient.toLowerCase());
    assert.equal(await frames.read.balanceOf([user]), 0n);
    assert.equal(await hap.read.balanceOf([user]), PRICE * 9n);
    assert.equal(await hap.read.balanceOf([recipient]), 0n);
    assert.equal(await hap.read.balanceOf([station.address]), PRICE);
    const events = await station.getEvents.FrameMinted();
    assert.equal(events.length, 1);
    assert.equal(events[0].args.user?.toLowerCase(), recipient.toLowerCase());
    assert.equal(events[0].args.tokenId, 1n);
    assert.equal(events[0].args.frameId, 2);
  });

  it("checks duplicates on the recipient even when the payer already owns that type", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([1, user], { account: userClient.account });
    await station.write.mintNFT_to([1, recipient], { account: userClient.account });
    await assert.rejects(station.write.mintNFT_to([1, recipient], { account: userClient.account }), /Frame already owned/);
    await assert.rejects(station.write.mintNFT_to([1, recipient]), /Frame already owned/);
    assert.equal(await frames.read.balanceOf([recipient]), 1n);
    assert.equal(await hap.read.balanceOf([station.address]), PRICE * 2n);
  });

  it("rejects a zero recipient before charging payment", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await assert.rejects(station.write.mintNFT_to([2, zeroAddress], { account: userClient.account }), /Recipient cannot be zero/);
    assert.equal(await hap.read.balanceOf([user]), PRICE * 10n);
    assert.equal(await hap.read.balanceOf([station.address]), 0n);
    assert.equal(await frames.read.totalSupply(), 0n);
  });

  it("preserves the original mintNFT entry point for the caller", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT([10], { account: userClient.account });
    assert.equal((await frames.read.ownerOf([1n])).toLowerCase(), user.toLowerCase());
    assert.equal(await hap.read.balanceOf([station.address]), PRICE);
  });

  it("requires payer approval even when the recipient has funds and approval", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await hap.write.mint([recipient, PRICE]);
    await hap.write.approve([station.address, maxUint256], { account: recipientClient.account });
    await hap.write.approve([station.address, 0n], { account: userClient.account });
    await assert.rejects(station.write.mintNFT_to([2, recipient], { account: userClient.account }), /ERC20InsufficientAllowance/);
    assert.equal(await frames.read.totalSupply(), 0n);
    assert.equal(await hap.read.balanceOf([recipient]), PRICE);
    assert.equal(await hap.read.balanceOf([user]), PRICE * 10n);
    assert.equal(await hap.read.balanceOf([station.address]), 0n);
  });

  it("allows another gift after transfer and different types for the same recipient", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([2, recipient], { account: userClient.account });
    await frames.write.transferFrom([recipient, newOwner, 1n], { account: recipientClient.account });
    await station.write.mintNFT_to([2, recipient], { account: userClient.account });
    await station.write.mintNFT_to([10, recipient], { account: userClient.account });
    assert.equal((await frames.read.ownerOf([1n])).toLowerCase(), newOwner.toLowerCase());
    assert.equal((await frames.read.ownerOf([2n])).toLowerCase(), recipient.toLowerCase());
    assert.equal(await frames.read.hasFrame([recipient, 2]), true);
    assert.equal(await frames.read.hasFrame([recipient, 10]), true);
    assert.equal(await frames.read.balanceOf([recipient]), 2n);
    assert.equal(await hap.read.balanceOf([station.address]), PRICE * 3n);
  });

  it("uses an updated price and enforces owner-only administration", async function () {
    const { hap, station } = await deploy();
    await assert.rejects(station.write.updateNFTPrice([1n], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    await assert.rejects(station.write.updateAvailableClaim([true], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    await assert.rejects(station.write.initializeFrames({ account: userClient.account }), /OwnableUnauthorizedAccount/);
    await assert.rejects(station.write.proposeNFTContractOwnership([newOwner], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    await assert.rejects(station.write.claimFee([0n], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    await station.write.updateNFTPrice([25n * 10n ** 18n]);
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([1, user], { account: userClient.account });
    assert.equal(await hap.read.balanceOf([station.address]), 25n * 10n ** 18n);
  });

  it("claims fees and transfers Frames ownership in two steps", async function () {
    const { hap, frames, station } = await deploy();
    await station.write.updateAvailableClaim([true]);
    await station.write.mintNFT_to([1, user], { account: userClient.account });
    await station.write.claimFee([PRICE]);
    assert.equal(await hap.read.balanceOf([station.address]), 0n);
    await station.write.proposeNFTContractOwnership([newOwner]);
    await assert.rejects(station.write.acceptNFTContractOwnership({ account: userClient.account }), /Not the pending owner/);
    await station.write.acceptNFTContractOwnership({ account: newOwnerClient.account });
    assert.equal((await frames.read.owner()).toLowerCase(), newOwner.toLowerCase());
    assert.equal(await station.read.pendingNFTContractOwner(), zeroAddress);
  });
});
