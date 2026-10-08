import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { network } from "hardhat";
import { keccak256, maxUint256, toBytes, zeroAddress } from "viem";

const OPERATOR_ROLE = keccak256(toBytes("OPERATOR_ROLE"));
const POINT_ROLE = keccak256(toBytes("POINT_ROLE"));
const CHALLENGE_ADMIN_ROLE = keccak256(toBytes("CHALLENGE_ADMIN_ROLE"));

describe("HeroArenaMeetTheTribe", async function () {
  const { viem } = await network.connect();
  const [ownerClient, operatorClient, userClient, strangerClient] = await viem.getWalletClients();
  const owner = ownerClient.account.address;
  const operator = operatorClient.account.address;
  const user = userClient.account.address;
  const stranger = strangerClient.account.address;

  async function deployAll() {
    const hapToken = await viem.deployContract("MockERC20");
    const profile = await viem.deployContract("HeroArenaProfile", [hapToken.address, 0n, 0n]);
    const challenges = await viem.deployContract("HeroArenaChallenges");
    const tribe = await viem.deployContract("HeroArenaMeetTheTribe", [
      challenges.address,
      profile.address,
    ]);

    await challenges.write.grantRole([CHALLENGE_ADMIN_ROLE, tribe.address]);
    await tribe.write.initLevels();
    await profile.write.grantRole([POINT_ROLE, tribe.address]);
    await tribe.write.grantRole([OPERATOR_ROLE, operator]);
    await tribe.write.updateAvailableSubmit([true]);
    await profile.write.addTeam(["Tribe Team", "Tribe team"]);
    await profile.write.createProfile([1n, maxUint256], { account: userClient.account });
    return { profile, challenges, tribe };
  }

  it("initializes contract references, owner, role, and level range", async function () {
    const { profile, challenges, tribe } = await deployAll();
    assert.equal((await tribe.read.HeroArenaChallengesSC()).toLowerCase(), challenges.address.toLowerCase());
    assert.equal((await tribe.read.HeroArenaProfileSC()).toLowerCase(), profile.address.toLowerCase());
    assert.equal((await tribe.read.owner()).toLowerCase(), owner.toLowerCase());
    assert.equal(await tribe.read.hasRole([await tribe.read.DEFAULT_ADMIN_ROLE(), owner]), true);
    assert.equal(await tribe.read.submitMinLevelId(), 22);
    assert.equal(await tribe.read.submitMaxLevelId(), 28);
  });

  it("initializes every Tribe level name and reward", async function () {
    const { challenges } = await deployAll();
    const [names, points] = await challenges.read.getLevelNameAndPointsBatch([[22, 23, 24, 25, 26, 27, 28]]);
    assert.deepEqual(names, ["He Stands Alone", "Pain Train", "Dwarf Go Boom", "Clear A Path", "Options Galore", "Think Carefully", "Warrior Time"]);
    assert.deepEqual(points, [10n, 10n, 10n, 25n, 20n, 15n, 25n]);
  });

  it("rejects repeated initialization and non-owner administration", async function () {
    const { tribe } = await deployAll();
    await assert.rejects(tribe.write.initLevels(), /Already initialized/);
    await assert.rejects(
      tribe.write.updateAvailableSubmit([false], { account: strangerClient.account }),
      /OwnableUnauthorizedAccount/,
    );
  });

  it("submits a level and credits the exact profile points", async function () {
    const { profile, challenges, tribe } = await deployAll();
    await tribe.write.submitLv([user, 22], { account: operatorClient.account });
    assert.equal(await challenges.read.lvCount([22]), 1n);
    assert.equal(await challenges.read.getSubmitStatus([user, 22]), true);
    assert.equal((await profile.read.getUserProfile([user]))[1], 10n);
  });

  it("submits all valid levels 22 through 28", async function () {
    const { profile, challenges, tribe } = await deployAll();
    for (let level = 22; level <= 28; level++) {
      await tribe.write.submitLv([user, level], { account: operatorClient.account });
      assert.equal(await challenges.read.getSubmitStatus([user, level]), true);
    }
    assert.equal((await profile.read.getUserProfile([user]))[1], 115n);
  });

  it("rejects disabled, out-of-range, duplicate, and unauthorized submissions", async function () {
    const { tribe } = await deployAll();
    await tribe.write.updateAvailableSubmit([false]);
    await assert.rejects(tribe.write.submitLv([user, 22], { account: operatorClient.account }), /Cannot submit/);
    await tribe.write.updateAvailableSubmit([true]);
    await assert.rejects(tribe.write.submitLv([user, 21], { account: operatorClient.account }), /Input levelId unavailable/);
    await assert.rejects(tribe.write.submitLv([user, 29], { account: operatorClient.account }), /Input levelId unavailable/);
    await tribe.write.submitLv([user, 22], { account: operatorClient.account });
    await assert.rejects(tribe.write.submitLv([user, 22], { account: operatorClient.account }), /User can only submit once/);
    await assert.rejects(tribe.write.submitLv([user, 23], { account: strangerClient.account }), /Not an operator role/);
  });

  it("synchronizes DEFAULT_ADMIN_ROLE when ownership transfers", async function () {
    const { tribe } = await deployAll();
    const adminRole = await tribe.read.DEFAULT_ADMIN_ROLE();
    await tribe.write.transferOwnership([stranger]);
    assert.equal(await tribe.read.hasRole([adminRole, stranger]), true);
    assert.equal(await tribe.read.hasRole([adminRole, owner]), false);
    await tribe.write.revokeRole([OPERATOR_ROLE, operator], { account: strangerClient.account });
    assert.equal(await tribe.read.hasRole([OPERATOR_ROLE, operator]), false);
  });

  it("rejects zero dependency addresses", async function () {
    const hapToken = await viem.deployContract("MockERC20");
    const profile = await viem.deployContract("HeroArenaProfile", [hapToken.address, 0n, 0n]);
    const challenges = await viem.deployContract("HeroArenaChallenges");
    await assert.rejects(viem.deployContract("HeroArenaMeetTheTribe", [zeroAddress, profile.address]), /Challenges cannot be zero/);
    await assert.rejects(viem.deployContract("HeroArenaMeetTheTribe", [challenges.address, zeroAddress]), /Profile cannot be zero/);
  });
});
