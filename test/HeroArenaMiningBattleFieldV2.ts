import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { network } from "hardhat";
import { decodeEventLog, maxUint256, zeroAddress } from "viem";

const PRICE = 100n * 10n ** 18n;

describe("HeroArenaMiningBattleFieldV2", async function () {
  const { viem } = await network.connect();
  const [ownerClient, userClient, newOwnerClient, recipientClient] = await viem.getWalletClients();
  const user = userClient.account.address;
  const newOwner = newOwnerClient.account.address;
  const recipient = recipientClient.account.address;

  async function deploy() {
    const hap = await viem.deployContract("MockERC20");
    const battleFields = await viem.deployContract("HeroArenaBattleFields");
    const mining = await viem.deployContract("HeroArenaMiningBattleFieldV2", [
      hap.address,
      battleFields.address,
      PRICE,
    ]);
    await battleFields.write.setBattleFieldNameAndCreatedTimestamp([2, "Existing battlefield"]);
    await battleFields.write.transferOwnership([mining.address]);
    await mining.write.initializeBattleFields();
    await hap.write.mint([user, 2_000n * 10n ** 18n]);
    await hap.write.approve([mining.address, maxUint256], { account: userClient.account });
    return { hap, mining, battleFields };
  }

  it("preserves metadata after the mining contract becomes NFT owner", async function () {
    const { mining, battleFields } = await deploy();
    assert.equal(await mining.read.nftPrice(), PRICE);
    assert.equal(
      (await mining.read.heroArenaBattleFieldsSC()).toLowerCase(),
      battleFields.address.toLowerCase(),
    );
    assert.equal(await mining.read.battleFieldsInitialized(), true);
    assert.equal((await battleFields.read.owner()).toLowerCase(), mining.address.toLowerCase());
    const [names] = await battleFields.read.getBattleFieldNameAndCreatedTimestampBatch([[2, 3, 4, 5, 6, 7, 8, 9]]);
    assert.deepEqual(names, ["Existing battlefield", "", "", "", "", "", "", ""]);
  });

  it("deploys before ownership transfer and initializes exactly once", async function () {
    const hap = await viem.deployContract("MockERC20");
    const battleFields = await viem.deployContract("HeroArenaBattleFields");
    const mining = await viem.deployContract("HeroArenaMiningBattleFieldV2", [
      hap.address,
      battleFields.address,
      PRICE,
    ]);
    await assert.rejects(mining.write.initializeBattleFields(), /V2 is not BattleFields owner/);
    await battleFields.write.transferOwnership([mining.address]);
    await mining.write.initializeBattleFields();
    await assert.rejects(mining.write.initializeBattleFields(), /BattleFields already initialized/);
  });

  it("mints every valid id and collects fees", async function () {
    const { hap, mining, battleFields } = await deploy();
    await mining.write.updateAvailableClaim([true]);
    for (let id = 2; id < 10; id++) {
      await mining.write.mintNFT([id], { account: userClient.account });
    }
    assert.equal(await battleFields.read.balanceOf([user]), 8n);
    assert.equal(await hap.read.balanceOf([mining.address]), PRICE * 8n);
  });

  it("prevents buying the same BattleField while it is still owned", async function () {
    const { hap, mining, battleFields } = await deploy();
    await mining.write.updateAvailableClaim([true]);
    await mining.write.mintNFT([2], { account: userClient.account });
    await assert.rejects(
      mining.write.mintNFT([2], { account: userClient.account }),
      /BattleField already owned/,
    );
    assert.equal(await battleFields.read.balanceOf([user]), 1n);
    assert.equal(await hap.read.balanceOf([mining.address]), PRICE);
  });

  it("allows buying the same BattleField again after transferring it", async function () {
    const { hap, mining, battleFields } = await deploy();
    await mining.write.updateAvailableClaim([true]);
    await mining.write.mintNFT([2], { account: userClient.account });
    await battleFields.write.transferFrom([user, recipient, 1n], {
      account: userClient.account,
    });
    await mining.write.mintNFT([2], { account: userClient.account });
    assert.equal(await battleFields.read.hasBattleField([user, 2]), true);
    assert.equal(await battleFields.read.hasBattleField([recipient, 2]), true);
    assert.equal(await hap.read.balanceOf([mining.address]), PRICE * 2n);
  });

  it("rejects disabled claims and both invalid id boundaries", async function () {
    const { mining } = await deploy();
    await assert.rejects(mining.write.mintNFT([2], { account: userClient.account }), /Cannot claim/);
    await mining.write.updateAvailableClaim([true]);
    await assert.rejects(mining.write.mintNFT([1], { account: userClient.account }), /Input battleFieldId too low/);
    await assert.rejects(mining.write.mintNFT([10], { account: userClient.account }), /Input battleFieldId unavailable/);
  });

  it("updates price and emits the corrected BattleFieldPriceUpdated event", async function () {
    const { hap, mining } = await deploy();
    const publicClient = await viem.getPublicClient();
    const hash = await mining.write.updateNFTPrice([25n * 10n ** 18n]);
    const receipt = await publicClient.getTransactionReceipt({ hash });
    assert.equal(receipt.status, "success");
    const event = decodeEventLog({ abi: mining.abi, ...receipt.logs[0] });
    assert.equal(event.eventName, "BattleFieldPriceUpdated");
    assert.deepEqual(event.args, { newPrice: 25n * 10n ** 18n });
    await mining.write.updateAvailableClaim([true]);
    await mining.write.mintNFT([2], { account: userClient.account });
    assert.equal(await hap.read.balanceOf([mining.address]), 25n * 10n ** 18n);
  });

  it("enforces owner-only administration", async function () {
    const { mining } = await deploy();
    await assert.rejects(mining.write.updateNFTPrice([1n], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    await assert.rejects(mining.write.updateAvailableClaim([true], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    await assert.rejects(mining.write.proposeNFTContractOwnership([newOwner], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    await assert.rejects(mining.write.claimFee([0n], { account: userClient.account }), /OwnableUnauthorizedAccount/);
  });

  it("claims fees and transfers the BattleFields ownership in two steps", async function () {
    const { hap, mining, battleFields } = await deploy();
    await mining.write.updateAvailableClaim([true]);
    await mining.write.mintNFT([2], { account: userClient.account });
    await mining.write.claimFee([PRICE]);
    assert.equal(await hap.read.balanceOf([mining.address]), 0n);
    await mining.write.proposeNFTContractOwnership([newOwner]);
    await assert.rejects(mining.write.acceptNFTContractOwnership({ account: userClient.account }), /Not the pending owner/);
    await mining.write.acceptNFTContractOwnership({ account: newOwnerClient.account });
    assert.equal((await battleFields.read.owner()).toLowerCase(), newOwner.toLowerCase());
    assert.equal(await mining.read.pendingNFTContractOwner(), zeroAddress);
  });

  it("rejects zero and EOA dependencies", async function () {
    const token = await viem.deployContract("MockERC20");
    const nft = await viem.deployContract("HeroArenaBattleFields");
    for (const [payment, battleFields, reason] of [
      [zeroAddress, nft.address, /PaymentToken cannot be zero/],
      [user, nft.address, /PaymentToken must be a contract/],
      [token.address, zeroAddress, /BattleFields cannot be zero/],
      [token.address, user, /BattleFields must be a contract/],
    ] as const) {
      await assert.rejects(viem.deployContract("HeroArenaMiningBattleFieldV2", [payment, battleFields, PRICE]), reason);
    }
  });

  it("requires initialization and restricts it to the owner", async function () {
    const token = await viem.deployContract("MockERC20");
    const nft = await viem.deployContract("HeroArenaBattleFields");
    const mining = await viem.deployContract("HeroArenaMiningBattleFieldV2", [token.address, nft.address, PRICE]);
    await mining.write.updateAvailableClaim([true]);
    await assert.rejects(mining.write.mintNFT([2], { account: userClient.account }), /BattleFields not initialized/);
    await nft.write.transferOwnership([mining.address]);
    await assert.rejects(mining.write.initializeBattleFields({ account: userClient.account }), /OwnableUnauthorizedAccount/);
    await mining.write.initializeBattleFields();
  });

  it("rolls back minting when allowance or balance is insufficient", async function () {
    const { hap, mining, battleFields } = await deploy();
    await mining.write.updateAvailableClaim([true]);
    await hap.write.approve([mining.address, 0n], { account: userClient.account });
    await assert.rejects(mining.write.mintNFT([2], { account: userClient.account }), /ERC20InsufficientAllowance/);
    await hap.write.approve([mining.address, maxUint256], { account: userClient.account });
    await hap.write.transfer([recipient, await hap.read.balanceOf([user])], { account: userClient.account });
    await assert.rejects(mining.write.mintNFT([2], { account: userClient.account }), /ERC20InsufficientBalance/);
    assert.equal(await battleFields.read.totalSupply(), 0n);
    assert.equal(await hap.read.balanceOf([mining.address]), 0n);
  });

  it("rejects fee-on-transfer payment and rolls back the entire transaction", async function () {
    const token = await viem.deployContract("MockFeeOnTransferERC20");
    const nft = await viem.deployContract("HeroArenaBattleFields");
    const mining = await viem.deployContract("HeroArenaMiningBattleFieldV2", [token.address, nft.address, PRICE]);
    await nft.write.transferOwnership([mining.address]);
    await mining.write.initializeBattleFields();
    await mining.write.updateAvailableClaim([true]);
    await token.write.mint([user, PRICE]);
    await token.write.approve([mining.address, PRICE], { account: userClient.account });
    await assert.rejects(mining.write.mintNFT([2], { account: userClient.account }), /Incorrect payment received/);
    assert.equal(await token.read.balanceOf([user]), PRICE);
    assert.equal(await token.read.totalSupply(), PRICE);
    assert.equal(await token.read.balanceOf([mining.address]), 0n);
    assert.equal(await nft.read.totalSupply(), 0n);
  });

  it("blocks payment callback reentrancy before the NFT is minted", async function () {
    const token = await viem.deployContract("MockBattleFieldReentrantToken");
    const nft = await viem.deployContract("HeroArenaBattleFields");
    const mining = await viem.deployContract("HeroArenaMiningBattleFieldV2", [token.address, nft.address, PRICE]);
    await nft.write.transferOwnership([mining.address]);
    await mining.write.initializeBattleFields();
    await mining.write.updateAvailableClaim([true]);
    await token.write.attack([mining.address]);
    assert.equal(await token.read.reentrySucceeded(), false);
    assert.equal(await nft.read.balanceOf([token.address]), 1n);
    assert.equal(await token.read.balanceOf([mining.address]), PRICE);
  });

  it("supports legacy NFT contracts without hasBattleField and checks existing holdings", async function () {
    const token = await viem.deployContract("MockERC20");
    const nft = await viem.deployContract("MockLegacyBattleFields");
    await nft.write.mint([user, 2]);
    const mining = await viem.deployContract("HeroArenaMiningBattleFieldV2", [token.address, nft.address, PRICE]);
    await nft.write.transferOwnership([mining.address]);
    await mining.write.initializeBattleFields();
    await mining.write.updateAvailableClaim([true]);
    await token.write.mint([user, PRICE]);
    await token.write.approve([mining.address, PRICE], { account: userClient.account });
    await assert.rejects(mining.write.mintNFT([2], { account: userClient.account }), /BattleField already owned/);
    await nft.write.transferFrom([user, recipient, 1n], { account: userClient.account });
    await mining.write.mintNFT([2], { account: userClient.account });
    assert.equal(await nft.read.balanceOf([user]), 1n);
    assert.equal(await token.read.balanceOf([mining.address]), PRICE);
  });

  it("supports free minting and cancellation or replacement of ownership proposals", async function () {
    const { hap, mining, battleFields } = await deploy();
    await mining.write.updateNFTPrice([0n]);
    await mining.write.updateAvailableClaim([true]);
    await mining.write.mintNFT([2], { account: userClient.account });
    assert.equal(await hap.read.balanceOf([mining.address]), 0n);
    await mining.write.proposeNFTContractOwnership([user]);
    await mining.write.proposeNFTContractOwnership([newOwner]);
    await assert.rejects(mining.write.acceptNFTContractOwnership({ account: userClient.account }), /Not the pending owner/);
    await mining.write.proposeNFTContractOwnership([zeroAddress]);
    await assert.rejects(mining.write.acceptNFTContractOwnership({ account: newOwnerClient.account }), /Not the pending owner/);
    assert.equal((await battleFields.read.owner()).toLowerCase(), mining.address.toLowerCase());
  });

  it("refunds payment if mint fails after NFT ownership has been handed off", async function () {
    const { hap, mining, battleFields } = await deploy();
    await mining.write.updateAvailableClaim([true]);
    await mining.write.proposeNFTContractOwnership([newOwner]);
    await mining.write.acceptNFTContractOwnership({ account: newOwnerClient.account });
    await assert.rejects(mining.write.mintNFT([2], { account: userClient.account }), /OwnableUnauthorizedAccount/);
    assert.equal(await hap.read.balanceOf([user]), 2_000n * 10n ** 18n);
    assert.equal(await hap.read.balanceOf([mining.address]), 0n);
    assert.equal(await battleFields.read.totalSupply(), 0n);
  });

  it("migrates from V1 through an admin while preserving NFTs, metadata and duplicate checks", async function () {
    const token = await viem.deployContract("MockERC20");
    const nft = await viem.deployContract("HeroArenaBattleFields");
    const v1 = await viem.deployContract("HeroArenaMiningBattleFieldV1", [token.address, nft.address, PRICE]);
    await nft.write.transferOwnership([v1.address]);
    await v1.write.initializeBattleFields();
    await v1.write.updateAvailableClaim([true]);
    await token.write.mint([user, PRICE * 3n]);
    await token.write.approve([v1.address, PRICE], { account: userClient.account });
    await v1.write.mintNFT([2], { account: userClient.account });
    const before = await nft.read.getBattleFieldNameAndCreatedTimestampBatch([[2, 3, 4, 5, 6, 7, 8, 9]]);
    const v2 = await viem.deployContract("HeroArenaMiningBattleFieldV2", [token.address, nft.address, PRICE]);
    await v1.write.updateAvailableClaim([false]);
    await v1.write.proposeNFTContractOwnership([ownerClient.account.address]);
    await v1.write.acceptNFTContractOwnership();
    await nft.write.transferOwnership([v2.address]);
    await v2.write.initializeBattleFields();
    await v2.write.updateAvailableClaim([true]);
    assert.deepEqual(await nft.read.getBattleFieldNameAndCreatedTimestampBatch([[2, 3, 4, 5, 6, 7, 8, 9]]), before);
    assert.equal((await nft.read.ownerOf([1n])).toLowerCase(), user.toLowerCase());
    await token.write.approve([v2.address, maxUint256], { account: userClient.account });
    await assert.rejects(v2.write.mintNFT([2], { account: userClient.account }), /BattleField already owned/);
    await v2.write.mintNFT([3], { account: userClient.account });
    assert.equal((await nft.read.ownerOf([2n])).toLowerCase(), user.toLowerCase());
    assert.equal(await nft.read.totalSupply(), 2n);
    assert.equal(await token.read.balanceOf([v1.address]), PRICE);
    assert.equal(await token.read.balanceOf([v2.address]), PRICE);
    await v1.write.claimFee([PRICE]);
    assert.equal(await token.read.balanceOf([v1.address]), 0n);
  });
});
