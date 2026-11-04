import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { network } from "hardhat";
import { keccak256, toBytes, zeroAddress, parseEther, maxUint256 } from "viem";

const LIQUIDATOR_ROLE = keccak256(toBytes("LIQUIDATOR_ROLE"));
const REG_FEE = parseEther("100");

describe("HeroArenaTournament (Deployer + Initializable)", async function () {
  const { viem } = await network.connect();
  const testClient = await viem.getTestClient();
  const publicClient = await viem.getPublicClient();

  const [ownerClient, aliceClient, bobClient, carolClient, strangerClient, liquidatorClient] =
    await viem.getWalletClients();

  const owner = ownerClient.account.address;
  const alice = aliceClient.account.address;
  const bob = bobClient.account.address;
  const carol = carolClient.account.address;
  const stranger = strangerClient.account.address;
  const liquidator = liquidatorClient.account.address;

  // ─── helpers ──────────────────────────────────────────────────────────────

  async function advanceTimeTo(ts: bigint) {
    await testClient.setNextBlockTimestamp({ timestamp: ts });
    await testClient.mine({ blocks: 1 });
  }

  async function futureTs(deltaSeconds: bigint) {
    const block = await publicClient.getBlock();
    return block.timestamp + deltaSeconds;
  }

  /**
   * Deploy the full stack and produce a WorldCup via the Deployer's create2 flow.
   * `admin` defaults to `owner` so onlyOwner calls can be made by the default client.
   */
  async function deploy(maxRegisteredPlayers = 128n) {
    const hap = await viem.deployContract("MockERC20");
    const strayToken = await viem.deployContract("MockERC20");
    const profile = await viem.deployContract("MockHeroArenaProfile");

    const deployer = await viem.deployContract("HeroArenaTournamentDeployerV1", [
      hap.address,
      profile.address,
    ]);

    await deployer.write.createTournament([owner, maxRegisteredPlayers]);
    const wcAddr = await deployer.read.currentWCAddress();
    const wc = await viem.getContractAt("HeroArenaTournamentV1", wcAddr);
    await wc.write.updateRegistrationFee([REG_FEE]);
    await wc.write.grantRole([LIQUIDATOR_ROLE, liquidator]);

    return { hap, strayToken, profile, deployer, wc };
  }

  async function openRegistration(wc: any) {
    await wc.write.setRegisterDeadline([await futureTs(7n * 24n * 60n * 60n)]);
  }

  async function createBattle(wc: any, players: [`0x${string}`, `0x${string}`]) {
    const deadline = await wc.read.registerDeadline();
    const block = await publicClient.getBlock();
    if (deadline > block.timestamp) await advanceTimeTo(deadline);
    return wc.write.createBattle(players, { account: liquidatorClient.account });
  }

  async function register(wc: any, hap: any, profile: any, playerClient: any) {
    const player = playerClient.account.address;
    await profile.write.setRegistered([player, true]);
    await hap.write.mint([player, REG_FEE]);
    await hap.write.approve([wc.address, REG_FEE], { account: playerClient.account });
    await wc.write.registerTournament([REG_FEE], { account: playerClient.account });
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Deployer
  // ═══════════════════════════════════════════════════════════════════════════

  describe("Deployer.createTournament", async function () {
    it("forwards deps into the deployed WorldCup (C-1)", async function () {
      const { wc, hap, profile } = await deploy();
      assert.equal((await wc.read.HapToken()).toLowerCase(), hap.address.toLowerCase());
      assert.equal(await wc.read.registrationFee(), REG_FEE);
      assert.equal(
        (await wc.read.HeroArenaProfileSC()).toLowerCase(),
        profile.address.toLowerCase(),
      );
      assert.equal((await wc.read.owner()).toLowerCase(), owner.toLowerCase());
    });

    it("keeps owner and explicitly appointed liquidator separate", async function () {
      const { wc } = await deploy();
      assert.equal(await wc.read.hasRole([LIQUIDATOR_ROLE, owner]), false);
      assert.equal(await wc.read.hasRole([LIQUIDATOR_ROLE, liquidator]), true);
    });

    it("rejects a zero admin (H-2)", async function () {
      const { deployer } = await deploy();
      await assert.rejects(
        deployer.write.createTournament([zeroAddress, 128n]),
        /admin cannot be zero/,
      );
    });

    it("deploys distinct contracts for identical params (H-1)", async function () {
      const { deployer } = await deploy();
      const first = await deployer.read.currentWCAddress();
      await deployer.write.createTournament([owner, 128n]);
      const second = await deployer.read.currentWCAddress();
      assert.notEqual(first.toLowerCase(), second.toLowerCase());
      assert.equal(await deployer.read.deployNonce(), 2n);
    });

    it("forwards an independent cap to each tournament and freezes it at initialization", async function () {
      const { wc, hap, profile, deployer } = await deploy(2n);
      assert.equal(await wc.read.maxRegisteredPlayers(), 2n);
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await profile.write.setRegistered([bob, true]);
      await wc.write.addRegisterPlayerAddresses([[bob]]);
      await profile.write.setRegistered([carol, true]);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[carol]]), /Registration limit reached/);
      await assert.rejects(
        wc.write.initialize([owner, hap.address, profile.address, 256n]),
        new RegExp(`AlreadyInitialized\\(\\)|${keccak256(toBytes("AlreadyInitialized()")).slice(0, 10)}`),
      );
      await deployer.write.createTournament([owner, 256n]);
      const other = await viem.getContractAt("HeroArenaTournamentV1", await deployer.read.currentWCAddress());
      assert.equal(await other.read.maxRegisteredPlayers(), 256n);
      assert.equal(await wc.read.maxRegisteredPlayers(), 2n);
    });

    it("rejects a zero cap through both the deployer and direct initialization", async function () {
      const { hap, profile, deployer } = await deploy();
      const previous = await deployer.read.currentWCAddress();
      await assert.rejects(deployer.write.createTournament([owner, 0n]), /Registration limit must be 2 at least/);
      assert.equal(await deployer.read.currentWCAddress(), previous);
      assert.equal(await deployer.read.deployNonce(), 1n);
      const direct = await viem.deployContract("HeroArenaTournamentV1");
      await assert.rejects(direct.write.initialize([owner, hap.address, profile.address, 0n]), /Registration limit must be 2 at least/);
      await direct.write.initialize([owner, hap.address, profile.address, 64n]);
      await direct.write.updateRegistrationFee([REG_FEE]);
      assert.equal(await direct.read.maxRegisteredPlayers(), 64n);
    });

    it("is owner-only", async function () {
      const { deployer } = await deploy();
      await assert.rejects(
        deployer.write.createTournament([owner, 128n], {
          account: strangerClient.account,
        }),
      );
    });
  });

  it("configures each tournament fee independently with zero as the default", async function () {
    const { wc, deployer } = await deploy();
    await deployer.write.createTournament([owner, 128n]);
    const other = await viem.getContractAt("HeroArenaTournamentV1", await deployer.read.currentWCAddress());
    assert.equal(await other.read.registrationFee(), 0n);
    await other.write.updateRegistrationFee([7n]);
    assert.equal(await other.read.registrationFee(), 7n);
    assert.equal(await wc.read.registrationFee(), REG_FEE);
  });

  it("allows owner fee changes until the first successful battle and locks them permanently", async function () {
    const { wc, hap, profile } = await deploy();
    await assert.rejects(wc.write.updateRegistrationFee([1n], { account: strangerClient.account }));
    await openRegistration(wc);
    await register(wc, hap, profile, aliceClient);
    await wc.write.updateRegistrationFee([REG_FEE / 2n]);
    await register(wc, hap, profile, bobClient);
    assert.equal(await wc.read.paidFee([alice]), REG_FEE);
    assert.equal(await wc.read.paidFee([bob]), REG_FEE / 2n);
    await advanceTimeTo(await wc.read.registerDeadline());
    await assert.rejects(wc.write.createBattle([alice, alice], { account: liquidatorClient.account }), /Players must differ/);
    await wc.write.updateRegistrationFee([0n]);
    assert.equal(await wc.read.registrationFee(), 0n);
    await createBattle(wc, [alice, bob]);
    await assert.rejects(wc.write.updateRegistrationFee([1n]), /Battle already created/);
    await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
    await assert.rejects(wc.write.updateRegistrationFee([0n]), /Battle already created/);
    assert.equal(await wc.read.registrationFee(), 0n);
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // Registration
  // ═══════════════════════════════════════════════════════════════════════════

  it("exposes no prize configuration, funding or distribution API", async function () {
    const { wc } = await deploy();
    const removed = new Set([
      "bonusToken", "bonusAmount", "updateBonusToken", "depositToken", "depositNative",
      "distributeRewards", "rewardsStarted", "rewardsDistributed", "rewardRatios",
      "rewardAmounts", "totalRewardRatio", "totalRewardPaid", "REWARD_RATIO_BASE",
    ]);
    assert.equal(wc.abi.some((item) => item.type === "function" && removed.has(item.name)), false);
    await assert.rejects(ownerClient.sendTransaction({ to: wc.address, value: 1n }));
  });

  describe("registration", async function () {
    async function fillRegistrations(wc: any, profile: any, count: number) {
      const players = Array.from({ length: count }, (_, i) =>
        `0x${BigInt(i + 1000).toString(16).padStart(40, "0")}` as `0x${string}`,
      );
      for (const player of players) await profile.write.setRegistered([player, true]);
      await wc.write.addRegisterPlayerAddresses([players]);
      return players;
    }

    it("accepts the 128th player and rejects the 129th without charging a fee", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      const freePlayers = await fillRegistrations(wc, profile, 127);
      assert.equal(await wc.read.maxRegisteredPlayers(), 128n);
      await register(wc, hap, profile, aliceClient);
      await profile.write.setRegistered([bob, true]);
      await hap.write.mint([bob, REG_FEE]);
      await hap.write.approve([wc.address, REG_FEE], { account: bobClient.account });
      await assert.rejects(wc.write.registerTournament([REG_FEE], { account: bobClient.account }), /Registration limit reached/);
      assert.equal(await hap.read.balanceOf([bob]), REG_FEE);
      assert.equal(await hap.read.balanceOf([wc.address]), REG_FEE);
      assert.equal(await wc.read.paidFee([bob]), 0n);
      assert.equal(await wc.read.registeredPlayerAddresses([bob]), false);
      assert.equal(await wc.read.registeredPlayerCount(), 128n);
      assert.equal(await wc.read.registrationPlayerCount(), 128n);
      await wc.write.addRegisterPlayerAddresses([[zeroAddress, freePlayers[0], alice]]);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[bob]]), /Registration limit reached/);
      assert.equal(await wc.read.registeredPlayerCount(), 128n);
    });

    it("rolls back an owner batch exceeding the cap and skips duplicate or zero addresses", async function () {
      const { wc, profile } = await deploy();
      await openRegistration(wc);
      await fillRegistrations(wc, profile, 127);
      await profile.write.setRegistered([alice, true]);
      await profile.write.setRegistered([bob, true]);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[alice, bob]]), /Registration limit reached/);
      assert.equal(await wc.read.registeredPlayerCount(), 127n);
      assert.equal(await wc.read.registrationPlayerCount(), 127n);
      assert.equal(await wc.read.registeredPlayerAddresses([alice]), false);
      assert.equal(await wc.read.registeredPlayerAddresses([bob]), false);
      await wc.write.addRegisterPlayerAddresses([[zeroAddress, alice, alice]]);
      assert.equal(await wc.read.registeredPlayerCount(), 128n);
      assert.equal(await wc.read.paidFee([alice]), 0n);
    });

    it("registers a profile owner and reserves the fee", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);

      assert.equal(await wc.read.registeredPlayerAddresses([alice]), true);
      assert.equal(await wc.read.paidFee([alice]), REG_FEE);
    });

    it("reverts when registration is closed", async function () {
      const { wc, profile } = await deploy();
      await profile.write.setRegistered([alice, true]);
      await assert.rejects(
        wc.write.registerTournament([REG_FEE], { account: aliceClient.account }),
        /Registration is closed/,
      );
    });

    it("reverts without a profile", async function () {
      const { wc } = await deploy();
      await openRegistration(wc);
      await assert.rejects(
        wc.write.registerTournament([REG_FEE], { account: aliceClient.account }),
        /Profile not registered/,
      );
    });

    it("enforces the maxFee slippage guard", async function () {
      const { wc, profile } = await deploy();
      await openRegistration(wc);
      await profile.write.setRegistered([alice, true]);
      await assert.rejects(
        wc.write.registerTournament([REG_FEE - 1n], { account: aliceClient.account }),
        /Fee exceeds maximum/,
      );
    });

    it("owner batch-add: skips zero/dup and charges no fee", async function () {
      const { wc, profile } = await deploy();
      await openRegistration(wc);
      await profile.write.setRegistered([bob, true]);
      await wc.write.addRegisterPlayerAddresses([[bob, zeroAddress, bob]]);
      assert.equal(await wc.read.registeredPlayerAddresses([bob]), true);
      assert.equal(await wc.read.paidFee([bob]), 0n);
    });

    it("owner batch-add requires an open deadline", async function () {
      const { wc, profile } = await deploy();
      await profile.write.setRegistered([bob, true]);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[bob]]), /Registration is closed/);
      await openRegistration(wc);
      await advanceTimeTo(await wc.read.registerDeadline());
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[bob]]), /Registration is closed/);
      await openRegistration(wc);
      await wc.write.setRegisterDeadline([0n]);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[bob]]), /Registration is closed/);
      assert.equal(await wc.read.registeredPlayerCount(), 0n);
    });

    it("owner batch-add checks profiles and rolls back the entire invalid batch", async function () {
      const { wc, profile } = await deploy();
      await openRegistration(wc);
      await profile.write.setRegistered([alice, true]);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[alice, bob]]), /Profile not registered/);
      assert.equal(await wc.read.registeredPlayerAddresses([alice]), false);
      assert.equal(await wc.read.registeredPlayerAddresses([bob]), false);
      assert.equal(await wc.read.registeredPlayerCount(), 0n);
      assert.equal(await wc.read.registrationPlayerCount(), 0n);
      await profile.write.setRegistered([bob, true]);
      await wc.write.addRegisterPlayerAddresses([[alice, bob]]);
      assert.equal(await wc.read.registeredPlayerCount(), 2n);
      assert.equal(await wc.read.paidFee([alice]), 0n);
      assert.equal(await wc.read.paidFee([bob]), 0n);
    });

    it("has no self-cancel entry point and rejects non-owner refunds", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      const functionNames = new Set<string>(
        wc.abi.filter((entry) => entry.type === "function").map((entry) => entry.name),
      );
      assert.equal(functionNames.has("cancelRegistration"), false);
      await assert.rejects(wc.write.startRefundAll({ account: aliceClient.account }));
      assert.equal(await wc.read.registeredPlayerAddresses([alice]), true);
    });

    it("reads current unique registrations and excludes successful refunds", async function () {
      const { wc, hap, profile } = await deploy();
      assert.deepEqual(await wc.read.getRegisteredPlayers(), []);
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await profile.write.setRegistered([bob, true]);
      await wc.write.addRegisterPlayerAddresses([[bob, alice, zeroAddress]]);
      const addresses = async () => (await wc.read.getRegisteredPlayers()).map((address) => address.toLowerCase());
      assert.deepEqual(await addresses(), [alice, bob].map((address) => address.toLowerCase()));
      await wc.write.startRefundAll();
      await wc.write.processRefunds([100n]);
      assert.deepEqual(await addresses(), []);
      assert.equal(await wc.read.registeredPlayerCount(), 0n);
      assert.equal(await wc.read.isRegistrationOpen(), false);
    });

    it("refunds only the 100 paid players and removes 28 free players without paying them", async function () {
      const { wc, hap, profile } = await deploy(128n);
      await openRegistration(wc);
      const paidPlayers = Array.from({ length: 100 }, (_, i) =>
        `0x${BigInt(i + 10000).toString(16).padStart(40, "0")}` as `0x${string}`,
      );
      const freePlayers = Array.from({ length: 28 }, (_, i) =>
        `0x${BigInt(i + 20000).toString(16).padStart(40, "0")}` as `0x${string}`,
      );
      for (const player of paidPlayers) {
        await profile.write.setRegistered([player, true]);
        await hap.write.mint([player, REG_FEE]);
        await testClient.setBalance({ address: player, value: parseEther("1") });
        await testClient.impersonateAccount({ address: player });
        try {
          await hap.write.approve([wc.address, REG_FEE], { account: player });
          await wc.write.registerTournament([REG_FEE], { account: player });
        } finally {
          await testClient.stopImpersonatingAccount({ address: player });
        }
      }
      for (const player of freePlayers) await profile.write.setRegistered([player, true]);
      await wc.write.addRegisterPlayerAddresses([freePlayers]);
      assert.equal(await wc.read.registeredPlayerCount(), 128n);
      assert.equal(await hap.read.balanceOf([wc.address]), 100n * REG_FEE);
      for (const player of freePlayers) assert.equal(await wc.read.paidFee([player]), 0n);
      await wc.write.startRefundAll();
      await wc.write.processRefunds([100n]);
      assert.equal(await wc.read.registeredPlayerCount(), 28n);
      await wc.write.processRefunds([27n]);
      assert.equal(await wc.read.registeredPlayerCount(), 1n);
      await wc.write.processRefunds([1n]);
      assert.equal(await wc.read.registeredPlayerCount(), 0n);
      await wc.write.processRefunds([100n]);
      for (const player of paidPlayers) assert.equal(await hap.read.balanceOf([player]), REG_FEE);
      for (const player of freePlayers) assert.equal(await hap.read.balanceOf([player]), 0n);
      assert.equal(await hap.read.balanceOf([wc.address]), 0n);
      assert.equal(await wc.read.getBattleCount(), 0n);
      assert.equal(await wc.read.failedRefundCount(), 0n);
    });

    it("refunds the last paid player without a battle and safely handles zero remaining players", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await wc.write.startRefundAll();
      assert.equal(await wc.read.registeredPlayerCount(), 1n);
      await wc.write.processRefunds([1n]);
      assert.equal(await wc.read.registeredPlayerCount(), 0n);
      assert.equal(await hap.read.balanceOf([alice]), REG_FEE);
      await wc.write.processRefunds([1n]);
      assert.equal(await hap.read.balanceOf([alice]), REG_FEE);
      assert.equal(await wc.read.getBattleCount(), 0n);
    });

    it("owner refunds all paid and free registrations before any battle", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await wc.write.updateRegistrationFee([REG_FEE / 2n]);
      await register(wc, hap, profile, bobClient);
      await profile.write.setRegistered([carol, true]);
      await wc.write.addRegisterPlayerAddresses([[carol]]);
      await wc.write.startRefundAll();
      await wc.write.processRefunds([100n]);
      for (const player of [alice, bob, carol]) {
        assert.equal(await wc.read.registeredPlayerAddresses([player]), false);
        assert.equal(await wc.read.paidFee([player]), 0n);
      }
      assert.equal(await hap.read.balanceOf([alice]), REG_FEE);
      assert.equal(await hap.read.balanceOf([bob]), REG_FEE);
      await wc.write.processRefunds([100n]); // no double refund
      assert.equal(await wc.read.registeredPlayerCount(), 0n);
    });

    it("freezes registration, pages registrations and advances refunds in bounded batches", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await assert.rejects(wc.write.processRefunds([1n]), /Refunds not started/);
      await wc.write.startRefundAll();
      await assert.rejects(wc.write.startRefundAll(), /Refunds already started/);
      await assert.rejects(wc.write.setRegisterDeadline([await futureTs(100n)]), /Refunds started/);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[carol]]), /Refunds started/);
      await assert.rejects(wc.write.registerTournament([REG_FEE], { account: carolClient.account }), /Registration is closed/);
      await assert.rejects(wc.write.processRefunds([0n]), /Invalid batch size/);
      await assert.rejects(wc.write.processRefunds([101n]), /Invalid batch size/);
      await assert.rejects(wc.write.processRefunds([1n], { account: aliceClient.account }));
      await assert.rejects(wc.write.retryFailedRefunds([[alice]]), /Initial refunds incomplete/);
      await wc.write.processRefunds([1n]);
      assert.equal(await wc.read.refundCursor(), 1n);
      assert.equal(await wc.read.registeredPlayerCount(), 1n);
      const [empty, next] = await wc.read.getRegisteredPlayersPage([0n, 1n]);
      assert.deepEqual(empty, []);
      assert.equal(next, 1n);
      const [page, end] = await wc.read.getRegisteredPlayersPage([next, 1n]);
      assert.deepEqual(page.map((address) => address.toLowerCase()), [bob.toLowerCase()]);
      assert.equal(end, await wc.read.registrationPlayerCount());
      await wc.write.processRefunds([1n]);
      assert.equal(await wc.read.refundCursor(), 2n);
      await assert.rejects(wc.write.retryFailedRefunds([[alice]], { account: aliceClient.account }));
    });

    it("requires the owner to finish the initial pass and explicitly resume battles", async function () {
      const hap = await viem.deployContract("MockRefundERC20");
      const profile = await viem.deployContract("MockHeroArenaProfile");
      const wc = await viem.deployContract("HeroArenaTournamentV1");
      await wc.write.initialize([owner, hap.address, profile.address, 128n]);
      await wc.write.updateRegistrationFee([REG_FEE]);
      await wc.write.grantRole([LIQUIDATOR_ROLE, liquidator]);
      await assert.rejects(wc.write.resumeAllBattles(), /Refunds not started/);
      await openRegistration(wc);
      for (const player of [aliceClient, bobClient, carolClient]) await register(wc, hap, profile, player);
      await hap.write.setBlockedRecipient([alice]);
      await wc.write.startRefundAll();
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }), /Refunds active/);
      await wc.write.processRefunds([1n]);
      await assert.rejects(wc.write.resumeAllBattles(), /Initial refunds incomplete/);
      await hap.write.setBlockedRecipient([bob]);
      await wc.write.processRefunds([100n]);
      assert.equal(await wc.read.refundCursor(), 3n);
      assert.equal(await wc.read.failedRefundCount(), 2n);
      assert.equal(await wc.read.registeredPlayerCount(), 2n);
      await assert.rejects(wc.write.resumeAllBattles({ account: liquidatorClient.account }));
      const hash = await wc.write.resumeAllBattles();
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      assert.ok(receipt.logs.some((log) => log.topics[0] === keccak256(toBytes("BattlesResumed(address,uint256)"))));
      assert.equal(await wc.read.battlesResumed(), true);
      await assert.rejects(wc.write.resumeAllBattles(), /Battles already resumed/);
      await assert.rejects(wc.write.processRefunds([100n]), /Battles resumed/);
      await assert.rejects(wc.write.retryFailedRefunds([[alice]]), /Battles resumed/);
      await assert.rejects(wc.write.startRefundAll(), /Refunds already started/);
      await assert.rejects(wc.write.registerTournament([REG_FEE], { account: carolClient.account }), /Registration is closed/);
      await assert.rejects(wc.write.setRegisterDeadline([await futureTs(100n)]), /Refunds started/);
      await assert.rejects(wc.write.createBattle([carol, alice], { account: liquidatorClient.account }), /player0 not registered/);
      await wc.write.createBattle([alice, bob], { account: liquidatorClient.account });
      await wc.write.stopCreateBattle();
      await wc.write.claimFee([2n * REG_FEE]);
      assert.equal(await hap.read.balanceOf([wc.address]), 0n);
      await assert.rejects(wc.write.retryFailedRefunds([[bob]]), /Battles resumed/);
    });

    it("cannot resume with fewer than two remaining players or after permanently stopping creation", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await wc.write.startRefundAll();
      await wc.write.processRefunds([100n]);
      await assert.rejects(wc.write.resumeAllBattles(), /Not enough remaining players/);
      await wc.write.stopCreateBattle();
      await assert.rejects(wc.write.resumeAllBattles(), /Battle creation permanently stopped/);
      assert.equal(await wc.read.battlesResumed(), false);
      await wc.write.processRefunds([100n]);
    });

    it("allows owner refunds after the deadline if no battle exists", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await advanceTimeTo(await futureTs(8n * 24n * 60n * 60n));
      await wc.write.startRefundAll();
      await wc.write.processRefunds([100n]);
      assert.equal(await hap.read.balanceOf([alice]), REG_FEE);
    });

    it("rejects all refunds after the first battle, including after settlement", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await register(wc, hap, profile, carolClient);
      await createBattle(wc, [alice, bob]);
      await assert.rejects(wc.write.startRefundAll(), /Battle already created/);
      await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
      await assert.rejects(wc.write.startRefundAll(), /Battle already created/);
      assert.equal(await wc.read.registeredPlayerAddresses([carol]), true);
    });

    it("skips a failed transfer, preserves its accounting and allows an owner retry", async function () {
      const hap = await viem.deployContract("MockRefundERC20");
      const profile = await viem.deployContract("MockHeroArenaProfile");
      const wc = await viem.deployContract("HeroArenaTournamentV1");
      await wc.write.initialize([owner, hap.address, profile.address, 128n]);
      await wc.write.updateRegistrationFee([REG_FEE]);
      await wc.write.grantRole([LIQUIDATOR_ROLE, liquidator]);
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await hap.write.setBlockedRecipient([alice]);
      await wc.write.startRefundAll();
      const hash = await wc.write.processRefunds([100n]);
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      assert.ok(receipt.logs.some((log) => log.topics[0] === keccak256(toBytes("RefundSkipped(address)"))));
      assert.equal(await wc.read.registeredPlayerAddresses([alice]), true);
      assert.equal(await wc.read.paidFee([alice]), REG_FEE);
      assert.deepEqual((await wc.read.getRegisteredPlayers()).map((address) => address.toLowerCase()), [alice.toLowerCase()]);
      assert.equal(await hap.read.balanceOf([alice]), 0n);
      assert.equal(await hap.read.balanceOf([bob]), REG_FEE);
      assert.equal(await wc.read.registeredPlayerAddresses([bob]), false);
      assert.equal(await wc.read.failedRefundCount(), 1n);
      assert.equal(await wc.read.refundFailed([alice]), true);
      await wc.write.retryFailedRefunds([[alice]]);
      assert.equal(await wc.read.failedRefundCount(), 1n);
      await hap.write.setBlockedRecipient([zeroAddress]);
      await wc.write.retryFailedRefunds([[alice]]);
      assert.equal(await wc.read.failedRefundCount(), 0n);
      assert.equal(await wc.read.refundFailed([alice]), false);
      assert.equal(await hap.read.balanceOf([alice]), REG_FEE);
      assert.equal(await hap.read.balanceOf([bob]), REG_FEE);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // Battle lifecycle
  // ═══════════════════════════════════════════════════════════════════════════

  describe("battle lifecycle", async function () {
    it("allows permanently stopping only at the deadline or when the deadline is zero", async function () {
      const { wc } = await deploy();
      await openRegistration(wc);
      const deadline = await wc.read.registerDeadline();
      await advanceTimeTo(deadline - 2n);
      await assert.rejects(wc.write.stopCreateBattle({ account: ownerClient.account }), /Registration deadline not reached/);
      assert.equal(await wc.read.battleCreationStopped(), false);
      await testClient.setNextBlockTimestamp({ timestamp: deadline });
      await wc.write.stopCreateBattle({ account: ownerClient.account });
      assert.equal(await wc.read.battleCreationStopped(), true);
      const { wc: closed } = await deploy();
      assert.equal(await closed.read.registerDeadline(), 0n);
      await closed.write.stopCreateBattle({ account: ownerClient.account });
      assert.equal(await closed.read.battleCreationStopped(), true);
    });

    it("permanently stops creation across ownership transfers and still settles existing battles", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      for (const player of [aliceClient, bobClient, carolClient]) await register(wc, hap, profile, player);
      await createBattle(wc, [alice, bob]);
      await createBattle(wc, [alice, carol]);
      assert.equal(await wc.read.battleCreationStopped(), false);
      await assert.rejects(wc.write.stopCreateBattle({ account: strangerClient.account }));
      assert.equal(await wc.read.battleCreationStopped(), false);
      await assert.rejects(wc.write.stopCreateBattle({ account: liquidatorClient.account }));
      const hash = await wc.write.stopCreateBattle({ account: ownerClient.account });
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      assert.ok(receipt.logs.some((log) => log.topics[0] === keccak256(toBytes("BattleCreationStopped(address)"))));
      assert.equal(await wc.read.battleCreationStopped(), true);
      await assert.rejects(wc.write.createBattle([bob, carol], { account: liquidatorClient.account }), /Battle creation permanently stopped/);
      await assert.rejects(wc.write.stopCreateBattle({ account: ownerClient.account }), /Battle creation permanently stopped/);
      await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
      await wc.write.closeBattle([2n], { account: liquidatorClient.account });
      assert.equal(await wc.read.settledBattleCount(), 2n);
      assert.equal(await wc.read.canWithdrawHap(), true);
      await wc.write.claimFee([3n * REG_FEE]);
      await wc.write.transferOwnership([bob]);
      await assert.rejects(wc.write.createBattle([bob, carol], { account: liquidatorClient.account }), /Battle creation permanently stopped/);
      assert.equal(await wc.read.getBattleCount(), 2n);
      assert.equal(await wc.read.participatedPlayerCount(), 3n);
    });

    it("cannot bypass the stop through deadlines or refunds and still permits refunds before any battle", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await wc.write.setRegisterDeadline([0n]);
      await wc.write.stopCreateBattle({ account: ownerClient.account });
      await assert.rejects(wc.write.setRegisterDeadline([await futureTs(100n)]), /Battle creation permanently stopped/);
      await wc.write.setRegisterDeadline([0n]);
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }), /Battle creation permanently stopped/);
      await wc.write.startRefundAll();
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }), /Battle creation permanently stopped/);
      await wc.write.processRefunds([100n]);
      assert.equal(await hap.read.balanceOf([alice]), REG_FEE);
      assert.equal(await hap.read.balanceOf([bob]), REG_FEE);
      assert.equal(await wc.read.battleCreationStopped(), true);
      assert.equal(await wc.read.getBattleCount(), 0n);
    });

    it("creates a battle seating both players", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await createBattle(wc, [alice, bob]);

      assert.equal(await wc.read.getBattleCount(), 1n);
      assert.equal(await wc.read.getBattleIdByPlayers([alice, bob]), 1n);
      assert.equal(await wc.read.getBattleIdByPlayers([bob, alice]), 1n);
      const b = await wc.read.getBattleInfo([1n]);
      assert.equal(b.player0Address.toLowerCase(), alice.toLowerCase());
      assert.equal(b.isEnded, false);
    });

    it("rejects unregistered / duplicate seats", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await assert.rejects(createBattle(wc, [alice, bob]), /player1 not registered/);
      await assert.rejects(createBattle(wc, [alice, alice]), /Players must differ/);
    });

    it("supports all six four-player round-robin pairs and rejects either duplicate ordering", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      for (const client of [aliceClient, bobClient, carolClient, strangerClient]) {
        await register(wc, hap, profile, client);
      }
      const players = [alice, bob, carol, stranger];
      assert.equal(await wc.read.getBattleIdByPlayers([alice, bob]), 0n);
      let id = 0n;
      for (let i = 0; i < players.length; ++i) {
        for (let j = i + 1; j < players.length; ++j) {
          await createBattle(wc, [players[i], players[j]]);
          ++id;
          assert.equal(await wc.read.getBattleIdByPlayers([players[i], players[j]]), id);
          assert.equal(await wc.read.getBattleIdByPlayers([players[j], players[i]]), id);
          const battle = await wc.read.getBattleInfo([id]);
          assert.equal(battle.player0Address.toLowerCase(), players[i].toLowerCase());
          assert.equal(battle.player1Address.toLowerCase(), players[j].toLowerCase());
          assert.equal(battle.isEnded, false);
        }
      }
      assert.equal(await wc.read.getBattleCount(), 6n);
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }), /Player pair already exists/);
      await assert.rejects(wc.write.createBattle([bob, alice], { account: liquidatorClient.account }), /Player pair already exists/);
      await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
      await assert.rejects(wc.write.createBattle([bob, alice], { account: liquidatorClient.account }), /Player pair already exists/);
      assert.equal(await wc.read.getBattleCount(), 6n);
      assert.equal(await wc.read.settledBattleCount(), 1n);
    });

    it("settles without changing fee withdrawal eligibility", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await createBattle(wc, [alice, bob]);

      await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
      const b = await wc.read.getBattleInfo([1n]);
      assert.equal(b.isEnded, true);
      assert.equal(b.winner.toLowerCase(), alice.toLowerCase());
      assert.equal(b.isDraw, false);
      assert.equal(await wc.read.claimableFee(), 0n);
      await wc.write.stopCreateBattle({ account: ownerClient.account });
      assert.equal(await wc.read.claimableFee(), 2n * REG_FEE);
    });

    it("closes a draw without a winner, prevents repeat endings and keeps its pair used", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await createBattle(wc, [alice, bob]);
      await assert.rejects(wc.write.closeBattle([999n], { account: liquidatorClient.account }), /Battle does not exist/);
      await assert.rejects(wc.write.closeBattle([1n], { account: strangerClient.account }));
      assert.equal(await wc.read.settledBattleCount(), 0n);
      const hash = await wc.write.closeBattle([1n], { account: liquidatorClient.account });
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      assert.ok(receipt.logs.some((log) => log.topics[0] === keccak256(toBytes("BattleClosed(uint256)"))));
      const battle = await wc.read.getBattleInfo([1n]);
      assert.equal(battle.isEnded, true);
      assert.equal(battle.isDraw, true);
      assert.equal(battle.winner, zeroAddress);
      assert.equal(await wc.read.settledBattleCount(), 1n);
      assert.equal(await hap.read.balanceOf([wc.address]), 2n * REG_FEE);
      await assert.rejects(wc.write.closeBattle([1n], { account: liquidatorClient.account }), /Battle already ended/);
      await assert.rejects(wc.write.settleBattle([1n, alice], { account: liquidatorClient.account }), /Battle already ended/);
      await assert.rejects(wc.write.createBattle([bob, alice], { account: liquidatorClient.account }), /Player pair already exists/);
      assert.equal(await wc.read.settledBattleCount(), 1n);
    });

    it("cannot turn a decided win into a draw", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await createBattle(wc, [alice, bob]);
      await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
      await assert.rejects(wc.write.closeBattle([1n], { account: liquidatorClient.account }), /Battle already ended/);
      const battle = await wc.read.getBattleInfo([1n]);
      assert.equal(battle.isDraw, false);
      assert.equal(battle.winner.toLowerCase(), alice.toLowerCase());
    });

    it("counts draws toward the settled battle count", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      for (const client of [aliceClient, bobClient, carolClient]) await register(wc, hap, profile, client);
      await createBattle(wc, [alice, bob]);
      await createBattle(wc, [alice, carol]);
      await wc.write.closeBattle([1n], { account: liquidatorClient.account });
      await wc.write.settleBattle([2n, alice], { account: liquidatorClient.account });
      assert.equal(await wc.read.settledBattleCount(), 2n);
    });

    it("creation and settlement require the liquidator role while stopping requires the owner", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await assert.rejects(wc.write.createBattle([alice, bob], { account: ownerClient.account }));
      await assert.rejects(wc.write.stopCreateBattle({ account: liquidatorClient.account }));
      await createBattle(wc, [alice, bob]);
      await assert.rejects(wc.write.settleBattle([1n, alice], { account: ownerClient.account }));
      await assert.rejects(wc.write.closeBattle([1n], { account: ownerClient.account }));
      await wc.write.revokeRole([LIQUIDATOR_ROLE, liquidator]);
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }));
      await assert.rejects(wc.write.stopCreateBattle({ account: liquidatorClient.account }));
      await assert.rejects(wc.write.settleBattle([1n, alice], { account: liquidatorClient.account }));
      await assert.rejects(wc.write.closeBattle([1n], { account: liquidatorClient.account }));
      await wc.write.grantRole([LIQUIDATOR_ROLE, liquidator]);
      await wc.write.stopCreateBattle({ account: ownerClient.account });
      await wc.write.closeBattle([1n], { account: liquidatorClient.account });
      assert.equal(await wc.read.settledBattleCount(), 1n);
    });

    it("settlement is liquidator-gated", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await createBattle(wc, [alice, bob]);
      await assert.rejects(
        wc.write.settleBattle([1n, alice], { account: strangerClient.account }),
      );
    });

    it("rejects an invalid winner", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await createBattle(wc, [alice, bob]);
      await assert.rejects(wc.write.settleBattle([1n, carol], { account: liquidatorClient.account }), /Invalid winner address/);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // Fees & rescue
  // ═══════════════════════════════════════════════════════════════════════════

  describe("fees & rescue", async function () {
    it("claimable fee is zero before any player has a battle seat", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      assert.equal(await wc.read.claimableFee(), 0n);
      await assert.rejects(wc.write.claimFee([1n]), /HAP withdrawal conditions not met/);
    });

    it("HAP rescue is blocked before players have battle seats", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await assert.rejects(
        wc.write.rescueExtraTokens([hap.address, owner, 1n]),
        /HAP withdrawal conditions not met/,
      );
    });

    it("rejects stopping before every player has a seat and can finish scheduling safely", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      for (const player of [aliceClient, bobClient, carolClient]) await register(wc, hap, profile, player);
      await createBattle(wc, [alice, bob]);
      await assert.rejects(wc.write.stopCreateBattle({ account: ownerClient.account }), /Some players have no battle/);
      assert.equal(await wc.read.battleCreationStopped(), false);
      assert.equal(await wc.read.participatedPlayerCount(), 2n);
      assert.equal(await wc.read.registeredPlayerCount(), 3n);
      assert.equal(await wc.read.canWithdrawHap(), false);
      assert.equal(await wc.read.claimableFee(), 0n);
      await assert.rejects(wc.write.claimFee([REG_FEE]), /HAP withdrawal conditions not met/);
      await assert.rejects(wc.write.rescueExtraTokens([hap.address, owner, REG_FEE]), /HAP withdrawal conditions not met/);
      assert.equal(await hap.read.balanceOf([wc.address]), 3n * REG_FEE);
      await createBattle(wc, [alice, carol]);
      await wc.write.stopCreateBattle({ account: ownerClient.account });
      await wc.write.claimFee([3n * REG_FEE]);
      assert.equal(await hap.read.balanceOf([wc.address]), 0n);
    });

    it("withdraws HAP only after all players have seats and creation is permanently stopped", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await register(wc, hap, profile, carolClient);
      await createBattle(wc, [alice, bob]);
      assert.equal(await wc.read.participatedPlayerCount(), 2n);
      assert.equal(await wc.read.hasParticipatedInBattle([carol]), false);
      assert.equal(await wc.read.canWithdrawHap(), false);
      assert.equal(await wc.read.claimableFee(), 0n);
      await assert.rejects(wc.write.claimFee([REG_FEE]), /HAP withdrawal conditions not met/);
      await assert.rejects(wc.write.rescueExtraTokens([hap.address, owner, REG_FEE]), /HAP withdrawal conditions not met/);
      await createBattle(wc, [alice, carol]);
      assert.equal(await wc.read.participatedPlayerCount(), 3n);
      assert.equal(await wc.read.hasParticipatedInBattle([carol]), true);
      assert.equal(await wc.read.canWithdrawHap(), false);
      assert.equal(await wc.read.claimableFee(), 0n);
      await assert.rejects(wc.write.claimFee([REG_FEE]), /HAP withdrawal conditions not met/);
      await assert.rejects(wc.write.rescueExtraTokens([hap.address, owner, REG_FEE]), /HAP withdrawal conditions not met/);
      await wc.write.stopCreateBattle({ account: ownerClient.account });
      assert.equal(await wc.read.canWithdrawHap(), true);
      assert.equal(await wc.read.claimableFee(), 3n * REG_FEE);
      const before = await hap.read.balanceOf([owner]);
      await wc.write.claimFee([3n * REG_FEE]);
      assert.equal(await hap.read.balanceOf([owner]), before + 3n * REG_FEE);
      assert.equal(await wc.read.claimableFee(), 0n);
      await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
    });

    it("includes free players, counts each address once and allows HAP rescue after coverage", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      for (const player of [aliceClient, bobClient, carolClient]) await register(wc, hap, profile, player);
      await profile.write.setRegistered([stranger, true]);
      await wc.write.addRegisterPlayerAddresses([[stranger]]);
      await createBattle(wc, [alice, bob]);
      await createBattle(wc, [alice, carol]);
      await createBattle(wc, [bob, carol]);
      assert.equal(await wc.read.participatedPlayerCount(), 3n);
      assert.equal(await wc.read.registeredPlayerCount(), 4n);
      assert.equal(await wc.read.canWithdrawHap(), false);
      await assert.rejects(wc.write.rescueExtraTokens([hap.address, owner, 1n]), /HAP withdrawal conditions not met/);
      await assert.rejects(wc.write.createBattle([carol, bob], { account: liquidatorClient.account }), /Player pair already exists/);
      assert.equal(await wc.read.participatedPlayerCount(), 3n);
      await createBattle(wc, [carol, stranger]);
      assert.equal(await wc.read.participatedPlayerCount(), 4n);
      assert.equal(await wc.read.settledBattleCount(), 0n);
      await wc.write.stopCreateBattle({ account: ownerClient.account });
      assert.equal(await wc.read.canWithdrawHap(), true);
      await wc.write.rescueExtraTokens([hap.address, owner, 3n * REG_FEE]);
      assert.equal(await hap.read.balanceOf([wc.address]), 0n);
    });

    it("permanently freezes registration after the first battle and allows later battles", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await register(wc, hap, profile, aliceClient);
      await register(wc, hap, profile, bobClient);
      await register(wc, hap, profile, carolClient);
      await profile.write.setRegistered([stranger, true]);
      await wc.write.addRegisterPlayerAddresses([[stranger]]);
      await createBattle(wc, [alice, bob]);
      assert.equal(await wc.read.isRegistrationOpen(), false);
      await assert.rejects(wc.write.setRegisterDeadline([await futureTs(100n)]), /Battle already created/);
      await assert.rejects(wc.write.setRegisterDeadline([0n]), /Battle already created/);
      await assert.rejects(wc.write.registerTournament([REG_FEE]), /Registration is closed/);
      await assert.rejects(wc.write.addRegisterPlayerAddresses([[stranger]]), /Registration is closed/);
      await wc.write.settleBattle([1n, alice], { account: liquidatorClient.account });
      await assert.rejects(wc.write.setRegisterDeadline([await futureTs(100n)]), /Battle already created/);
      await wc.write.createBattle([carol, stranger], { account: liquidatorClient.account });
      assert.equal(await wc.read.getBattleCount(), 2n);
    });

    it("requires an expired nonzero deadline to create a battle", async function () {
      const { wc, profile } = await deploy();
      await openRegistration(wc);
      await profile.write.setRegistered([alice, true]);
      await profile.write.setRegistered([bob, true]);
      await wc.write.addRegisterPlayerAddresses([[alice, bob]]);
      await wc.write.setRegisterDeadline([0n]);
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }), /Registration deadline not reached/);
      await openRegistration(wc);
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }), /Registration deadline not reached/);
      await wc.write.setRegisterDeadline([0n]);
      await assert.rejects(wc.write.createBattle([alice, bob], { account: liquidatorClient.account }), /Registration deadline not reached/);
      await openRegistration(wc);
      await advanceTimeTo(await wc.read.registerDeadline());
      await wc.write.createBattle([alice, bob], { account: liquidatorClient.account });
      assert.equal(await wc.read.getBattleCount(), 1n);
    });

    it("rescue recovers a foreign token", async function () {
      const { wc, strayToken } = await deploy();
      await strayToken.write.mint([wc.address, parseEther("5")]);
      await wc.write.rescueExtraTokens([strayToken.address, stranger, parseEther("5")]);
      assert.equal(await strayToken.read.balanceOf([stranger]), parseEther("5"));
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // Ownership / role sync (M-1)
  // ═══════════════════════════════════════════════════════════════════════════

  describe("ownership/role sync (M-1)", async function () {
    it("transferOwnership moves DEFAULT_ADMIN_ROLE with the owner", async function () {
      const { wc } = await deploy();
      const adminRole = await wc.read.DEFAULT_ADMIN_ROLE();
      await wc.write.transferOwnership([bob]);
      assert.equal((await wc.read.owner()).toLowerCase(), bob.toLowerCase());
      assert.equal(await wc.read.hasRole([adminRole, bob]), true);
      assert.equal(await wc.read.hasRole([adminRole, owner]), false);
    });

    it("opting out of slippage with maxUint256 still registers", async function () {
      const { wc, hap, profile } = await deploy();
      await openRegistration(wc);
      await profile.write.setRegistered([alice, true]);
      await hap.write.mint([alice, REG_FEE]);
      await hap.write.approve([wc.address, REG_FEE], { account: aliceClient.account });
      await wc.write.registerTournament([maxUint256], { account: aliceClient.account });
      assert.equal(await wc.read.registeredPlayerAddresses([alice]), true);
    });
  });
});
