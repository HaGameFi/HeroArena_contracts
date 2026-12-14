import "@nomicfoundation/hardhat-toolbox-viem";

import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { network } from "hardhat";
import { keccak256, toBytes, zeroAddress, parseEther } from "viem";

const LIQUIDATOR_ROLE = keccak256(toBytes("LIQUIDATOR_ROLE"));
const FEE = parseEther("100");

describe("HeroArenaTournamentV2", async function () {
  const { viem } = await network.connect({ network: "hardhatMainnet" as any });
  const publicClient = await viem.getPublicClient();
  const testClient = await viem.getTestClient();
  const [ownerClient, aliceClient, bobClient, carolClient, strangerClient, liquidatorClient] = await viem.getWalletClients();
  const owner = ownerClient.account.address;
  const alice = aliceClient.account.address;
  const bob = bobClient.account.address;
  const carol = carolClient.account.address;
  const zero = zeroAddress;

  async function futureTimestamp() {
    return (await publicClient.getBlock()).timestamp + 3600n;
  }

  async function deploy() {
    const token = await viem.deployContract("MockERC20");
    const profile = await viem.deployContract("MockHeroArenaProfile");
    const deployer = await viem.deployContract("HeroArenaTournamentDeployerV2", [token.address, profile.address]);
    await deployer.write.createTournament([owner, 128n]);
    const tournament = await viem.getContractAt("HeroArenaTournamentV2", await deployer.read.currentTournamentAddress());
    await tournament.write.updateRegistrationFee([FEE]);
    await tournament.write.grantRole([LIQUIDATOR_ROLE, liquidatorClient.account.address]);
    return { token, profile, deployer, tournament };
  }

  async function open(tournament: any) {
    await tournament.write.setRegisterDeadline([await futureTimestamp()]);
  }

  async function register(tournament: any, token: any, profile: any, player: any) {
    const address = player.account.address;
    await profile.write.setRegistered([address, true]);
    await token.write.mint([address, FEE]);
    await token.write.approve([tournament.address, FEE], { account: player.account });
    await tournament.write.registerTournament([FEE], { account: player.account });
  }

  async function atDeadline(tournament: any) {
    await testClient.setNextBlockTimestamp({ timestamp: await tournament.read.registerDeadline() });
    await testClient.mine({ blocks: 1 });
  }

  it("deploys initialized instances with unique addresses and forwarded dependencies", async () => {
    const { token, profile, deployer, tournament } = await deploy();
    assert.equal((await tournament.read.PaymentToken()).toLowerCase(), token.address.toLowerCase());
    assert.equal((await tournament.read.HeroArenaProfileSC()).toLowerCase(), profile.address.toLowerCase());
    assert.equal((await tournament.read.owner()).toLowerCase(), owner.toLowerCase());
    assert.equal(await tournament.read.maxRegisteredPlayers(), 128n);
    assert.equal(await tournament.read.hasRole([LIQUIDATOR_ROLE, owner]), false);
    const first = await deployer.read.currentTournamentAddress();
    await deployer.write.createTournament([owner, 128n]);
    assert.notEqual((await deployer.read.currentTournamentAddress()).toLowerCase(), first.toLowerCase());
    assert.equal(await deployer.read.deployNonce(), 2n);
    await assert.rejects(deployer.write.createTournament([zero, 128n]), /admin cannot be zero/);
    await assert.rejects(deployer.write.createTournament([owner, 1n]), /Registration limit must be 2 at least/);
    await assert.rejects(deployer.write.recoverWrongTokens([token.address]), /Balance must be > 0/);
  });

  it("validates registration, profile ownership, max fee and duplicate entries", async () => {
    const { token, profile, tournament } = await deploy();
    await assert.rejects(tournament.write.registerTournament([FEE], { account: aliceClient.account }), /Registration is closed/);
    await open(tournament);
    await profile.write.setRegistered([alice, true]);
    await token.write.mint([alice, FEE]);
    await token.write.approve([tournament.address, FEE], { account: aliceClient.account });
    await assert.rejects(tournament.write.registerTournament([FEE - 1n], { account: aliceClient.account }), /Fee exceeds maximum/);
    await tournament.write.registerTournament([FEE], { account: aliceClient.account });
    assert.equal(await tournament.read.paidFee([alice]), FEE);
    await assert.rejects(tournament.write.registerTournament([FEE], { account: aliceClient.account }), /Already registered/);
    await profile.write.setRegistered([bob, true]);
    await tournament.write.addRegisterPlayerAddresses([[zero, bob, bob]]);
    assert.equal(await tournament.read.registeredPlayerCount(), 2n);
    assert.equal(await tournament.read.paidFee([bob]), 0n);
  });

  it("processes refunds in batches and rejects resuming after everyone is refunded", async () => {
    const { token, profile, tournament } = await deploy();
    await open(tournament);
    await register(tournament, token, profile, aliceClient);
    await register(tournament, token, profile, bobClient);
    await register(tournament, token, profile, carolClient);
    await tournament.write.startRefundAll();
    assert.equal(await tournament.read.refundPlayerCount(), 3n);
    await assert.rejects(tournament.write.processRefunds([0n]), /Invalid batch size/);
    await tournament.write.processRefunds([1n]);
    assert.equal(await tournament.read.refundCursor(), 1n);
    assert.equal(await tournament.read.registeredPlayerCount(), 2n);
    await assert.rejects(tournament.write.resumeAllBattles(), /Initial refunds incomplete/);
    await tournament.write.processRefunds([100n]);
    assert.equal(await token.read.balanceOf([alice]), FEE);
    assert.equal(await tournament.read.registeredPlayerCount(), 0n);
    await assert.rejects(tournament.write.resumeAllBattles(), /Not enough remaining players/);
  });

  it("retries failed refunds while preserving failed recipients and resumes with two remaining players", async () => {
    const token = await viem.deployContract("MockRefundERC20");
    const profile = await viem.deployContract("MockHeroArenaProfile");
    const tournament = await viem.deployContract("HeroArenaTournamentV2");
    await tournament.write.initialize([owner, token.address, profile.address, 8n]);
    await tournament.write.updateRegistrationFee([FEE]);
    await tournament.write.grantRole([LIQUIDATOR_ROLE, liquidatorClient.account.address]);
    await open(tournament);
    for (const player of [aliceClient, bobClient, carolClient]) {
      const address = player.account.address;
      await profile.write.setRegistered([address, true]);
      await token.write.mint([address, FEE]);
      await token.write.approve([tournament.address, FEE], { account: player.account });
      await tournament.write.registerTournament([FEE], { account: player.account });
    }
    await token.write.setBlockedRecipient([alice]);
    await tournament.write.startRefundAll();
    await tournament.write.processRefunds([100n]);
    assert.equal(await tournament.read.failedRefundCount(), 1n);
    assert.equal(await tournament.read.registeredPlayerCount(), 1n);
    await assert.rejects(tournament.write.resumeAllBattles(), /Not enough remaining players/);
    await token.write.setBlockedRecipient([bob]);
    await tournament.write.retryFailedRefunds([[alice]]);
    assert.equal(await tournament.read.failedRefundCount(), 2n);
    assert.equal(await tournament.read.registeredPlayerCount(), 2n);
    await tournament.write.resumeAllBattles();
    assert.equal(await tournament.read.battlesResumed(), true);
    await assert.rejects(tournament.write.retryFailedRefunds([[alice]]), /Battles resumed/);
    await tournament.write.createBattle([alice, bob], { account: liquidatorClient.account });
  });

  it("requires explicit liquidator authorization, enforces unique pairs, and allows stopping after all are seated", async () => {
    const { token, profile, tournament } = await deploy();
    await open(tournament);
    await register(tournament, token, profile, aliceClient);
    await register(tournament, token, profile, bobClient);
    await register(tournament, token, profile, carolClient);
    await atDeadline(tournament);
    await assert.rejects(tournament.write.createBattle([alice, bob], { account: strangerClient.account }));
    await tournament.write.createBattle([alice, bob], { account: liquidatorClient.account });
    await assert.rejects(tournament.write.createBattle([bob, alice], { account: liquidatorClient.account }), /Player pair already exists/);
    await assert.rejects(tournament.write.stopCreateBattle(), /Some players have no battle/);
    await tournament.write.createBattle([alice, carol], { account: liquidatorClient.account });
    await tournament.write.stopCreateBattle();
    assert.equal(await tournament.read.battleCreationStopped(), true);
    await assert.rejects(tournament.write.createBattle([bob, carol], { account: liquidatorClient.account }), /Battle creation permanently stopped/);
  });

  it("settles wins and draws and synchronizes ownership with the admin role", async () => {
    const { token, profile, tournament } = await deploy();
    await open(tournament);
    await register(tournament, token, profile, aliceClient);
    await register(tournament, token, profile, bobClient);
    await register(tournament, token, profile, carolClient);
    await atDeadline(tournament);
    await tournament.write.createBattle([alice, bob], { account: liquidatorClient.account });
    await tournament.write.settleBattle([1n, alice], { account: liquidatorClient.account });
    await tournament.write.createBattle([alice, carol], { account: liquidatorClient.account });
    await tournament.write.closeBattle([2n], { account: liquidatorClient.account });
    assert.equal(await tournament.read.settledBattleCount(), 2n);
    await tournament.write.transferOwnership([bob]);
    assert.equal(await tournament.read.hasRole([await tournament.read.DEFAULT_ADMIN_ROLE(), bob]), true);
    assert.equal(await tournament.read.hasRole([await tournament.read.DEFAULT_ADMIN_ROLE(), owner]), false);
  });
});
