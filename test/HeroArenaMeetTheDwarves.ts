import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { network } from "hardhat";
import { keccak256, maxUint256, toBytes, zeroAddress } from "viem";

const OPERATOR_ROLE = keccak256(toBytes("OPERATOR_ROLE"));
const POINT_ROLE = keccak256(toBytes("POINT_ROLE"));
const CHALLENGE_ADMIN_ROLE = keccak256(toBytes("CHALLENGE_ADMIN_ROLE"));

describe("HeroArenaMeetTheDwarves", async function () {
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
    const dwarves = await viem.deployContract("HeroArenaMeetTheDwarves", [
      challenges.address,
      profile.address,
    ]);

    await challenges.write.grantRole([CHALLENGE_ADMIN_ROLE, dwarves.address]);
    await dwarves.write.initLevels();
    await profile.write.grantRole([POINT_ROLE, dwarves.address]);
    await dwarves.write.grantRole([OPERATOR_ROLE, operator]);
    await dwarves.write.updateAvailableSubmit([true]);
    await profile.write.addTeam(["Dwarves", "Dwarves team"]);
    await profile.write.createProfile([1n, maxUint256], { account: userClient.account });
    return { profile, challenges, dwarves };
  }

  it("initializes contract references, owner, role, and level range", async function () {
    const { profile, challenges, dwarves } = await deployAll();
    assert.equal((await dwarves.read.HeroArenaChallengesSC()).toLowerCase(), challenges.address.toLowerCase());
    assert.equal((await dwarves.read.HeroArenaProfileSC()).toLowerCase(), profile.address.toLowerCase());
    assert.equal((await dwarves.read.owner()).toLowerCase(), owner.toLowerCase());
    assert.equal(await dwarves.read.hasRole([await dwarves.read.DEFAULT_ADMIN_ROLE(), owner]), true);
    assert.equal(await dwarves.read.submitMinLevelId(), 15);
    assert.equal(await dwarves.read.submitMaxLevelId(), 21);
  });

  it("initializes every Dwarves level name and reward", async function () {
    const { challenges } = await deployAll();
    const [names, points] = await challenges.read.getLevelNameAndPointsBatch([[15, 16, 17, 18, 19, 20, 21]]);
    assert.deepEqual(names, ["Suprise Attack", "Pick Me, Pick Me!", "Weakend Foes", "OutNumbered", "Team Effort", "ShotGun Fun", "Decisions"]);
    assert.deepEqual(points, [10n, 15n, 15n, 20n, 20n, 15n, 25n]);
  });

  it("rejects repeated initialization and non-owner administration", async function () {
    const { dwarves } = await deployAll();
    await assert.rejects(dwarves.write.initLevels(), /Already initialized/);
    await assert.rejects(
      dwarves.write.updateAvailableSubmit([false], { account: strangerClient.account }),
      /OwnableUnauthorizedAccount/,
    );
  });

  it("submits a level and credits the exact profile points", async function () {
    const { profile, challenges, dwarves } = await deployAll();
    await dwarves.write.submitLv([user, 15], { account: operatorClient.account });
    assert.equal(await challenges.read.lvCount([15]), 1n);
    assert.equal(await challenges.read.getSubmitStatus([user, 15]), true);
    assert.equal((await profile.read.getUserProfile([user]))[1], 10n);
  });

  it("submits all valid levels 15 through 21", async function () {
    const { profile, challenges, dwarves } = await deployAll();
    for (let level = 15; level <= 21; level++) {
      await dwarves.write.submitLv([user, level], { account: operatorClient.account });
      assert.equal(await challenges.read.getSubmitStatus([user, level]), true);
    }
    assert.equal((await profile.read.getUserProfile([user]))[1], 120n);
  });

  it("rejects disabled, out-of-range, duplicate, and unauthorized submissions", async function () {
    const { dwarves } = await deployAll();
    await dwarves.write.updateAvailableSubmit([false]);
    await assert.rejects(dwarves.write.submitLv([user, 15], { account: operatorClient.account }), /Cannot submit/);
    await dwarves.write.updateAvailableSubmit([true]);
    await assert.rejects(dwarves.write.submitLv([user, 14], { account: operatorClient.account }), /Input levelId unavailable/);
    await assert.rejects(dwarves.write.submitLv([user, 22], { account: operatorClient.account }), /Input levelId unavailable/);
    await dwarves.write.submitLv([user, 15], { account: operatorClient.account });
    await assert.rejects(dwarves.write.submitLv([user, 15], { account: operatorClient.account }), /User can only submit once/);
    await assert.rejects(dwarves.write.submitLv([user, 16], { account: strangerClient.account }), /Not an operator role/);
  });

  it("synchronizes DEFAULT_ADMIN_ROLE when ownership transfers", async function () {
    const { dwarves } = await deployAll();
    const adminRole = await dwarves.read.DEFAULT_ADMIN_ROLE();
    await dwarves.write.transferOwnership([stranger]);
    assert.equal(await dwarves.read.hasRole([adminRole, stranger]), true);
    assert.equal(await dwarves.read.hasRole([adminRole, owner]), false);
    await dwarves.write.revokeRole([OPERATOR_ROLE, operator], { account: strangerClient.account });
    assert.equal(await dwarves.read.hasRole([OPERATOR_ROLE, operator]), false);
  });

  it("rejects zero dependency addresses", async function () {
    const hapToken = await viem.deployContract("MockERC20");
    const profile = await viem.deployContract("HeroArenaProfile", [hapToken.address, 0n, 0n]);
    const challenges = await viem.deployContract("HeroArenaChallenges");
    await assert.rejects(viem.deployContract("HeroArenaMeetTheDwarves", [zeroAddress, profile.address]), /Challenges cannot be zero/);
    await assert.rejects(viem.deployContract("HeroArenaMeetTheDwarves", [challenges.address, zeroAddress]), /Profile cannot be zero/);
  });
});
