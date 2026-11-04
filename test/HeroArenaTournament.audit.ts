import assert from "node:assert/strict";
import { it } from "node:test";
import { network } from "hardhat";
import { keccak256, toBytes } from "viem";

it("audit: retained admin and cancelled HAP lock", async () => {
  const { viem } = await network.connect();
  const [owner, oldAdmin, newOwner, alice, bob, carol] = await viem.getWalletClients();
  const client = await viem.getPublicClient();
  const clock = await viem.getTestClient();
  const hap = await viem.deployContract("MockERC20");
  const profile = await viem.deployContract("MockHeroArenaProfile");
  const wc = await viem.deployContract("HeroArenaTournamentV1");
  await wc.write.initialize([owner.account.address, hap.address, profile.address, 128n]);
  const adminRole = await wc.read.DEFAULT_ADMIN_ROLE();
  const liquidatorRole = keccak256(toBytes("LIQUIDATOR_ROLE"));
  await wc.write.grantRole([adminRole, oldAdmin.account.address]);
  await wc.write.transferOwnership([newOwner.account.address]);
  assert.equal(await wc.read.hasRole([adminRole, oldAdmin.account.address]), true);
  await wc.write.grantRole([liquidatorRole, oldAdmin.account.address], { account: oldAdmin.account });
  await wc.write.revokeRole([adminRole, newOwner.account.address], { account: oldAdmin.account });
  assert.equal(await wc.read.hasRole([adminRole, newOwner.account.address]), false);

  const deadline = (await client.getBlock()).timestamp + 100n;
  await wc.write.setRegisterDeadline([deadline], { account: newOwner.account });
  for (const player of [alice, bob, carol]) await profile.write.setRegistered([player.account.address, true]);
  await wc.write.addRegisterPlayerAddresses([[alice.account.address, bob.account.address, carol.account.address]], { account: newOwner.account });
  await clock.setNextBlockTimestamp({ timestamp: deadline });
  await clock.mine({ blocks: 1 });
  await wc.write.createBattle([alice.account.address, bob.account.address], { account: oldAdmin.account });
  await wc.write.settleBattle([1n, alice.account.address], { account: oldAdmin.account });
  const cancelled = await viem.deployContract("HeroArenaTournamentV1");
  await cancelled.write.initialize([owner.account.address, hap.address, profile.address, 128n]);
  await hap.write.mint([cancelled.address, 123n]);
  await cancelled.write.startRefundAll();
  assert.equal(await cancelled.read.registeredPlayerCount(), 0n);
  assert.equal(await cancelled.read.canWithdrawHap(), false);
  await assert.rejects(cancelled.write.claimFee([123n]));
  await assert.rejects(cancelled.write.rescueExtraTokens([hap.address, owner.account.address, 123n]));
  await assert.rejects(cancelled.write.createBattle([alice.account.address, bob.account.address]));
});

it("audit regression: rejects a one-player cap", async () => {
  const { viem } = await network.connect();
  const [owner] = await viem.getWalletClients();
  const hap = await viem.deployContract("MockERC20");
  const profile = await viem.deployContract("MockHeroArenaProfile");
  const wc = await viem.deployContract("HeroArenaTournamentV1");
  await assert.rejects(
    wc.write.initialize([owner.account.address, hap.address, profile.address, 1n]),
    /Registration limit must be 2 at least/,
  );
});

it("audit: a sole failed refund recipient cannot enter a battle or unlock surplus HAP", async () => {
  const { viem } = await network.connect();
  const [owner, alice, bob] = await viem.getWalletClients();
  const hap = await viem.deployContract("MockRefundERC20");
  const profile = await viem.deployContract("MockHeroArenaProfile");
  const wc = await viem.deployContract("HeroArenaTournamentV1");
  await wc.write.initialize([owner.account.address, hap.address, profile.address, 128n]);
  await wc.write.updateRegistrationFee([100n]);
  await wc.write.grantRole([keccak256(toBytes("LIQUIDATOR_ROLE")), owner.account.address]);
  const client = await viem.getPublicClient();
  await wc.write.setRegisterDeadline([(await client.getBlock()).timestamp + 100n]);
  for (const player of [alice, bob]) {
    await profile.write.setRegistered([player.account.address, true]);
    await hap.write.mint([player.account.address, 100n]);
    await hap.write.approve([wc.address, 100n], { account: player.account });
    await wc.write.registerTournament([100n], { account: player.account });
  }
  await hap.write.mint([wc.address, 50n]);
  await hap.write.setBlockedRecipient([alice.account.address]);
  await wc.write.startRefundAll();
  await wc.write.processRefunds([100n]);
  assert.equal(await wc.read.registeredPlayerCount(), 1n);
  assert.equal(await wc.read.failedRefundCount(), 1n);
  await assert.rejects(wc.write.resumeAllBattles(), /Not enough remaining players/);
  assert.equal(await hap.read.balanceOf([wc.address]), 150n);
  await assert.rejects(wc.write.createBattle([alice.account.address, bob.account.address]), /Refunds active/);
  await assert.rejects(wc.write.rescueExtraTokens([hap.address, owner.account.address, 50n]), /HAP withdrawal conditions not met/);
  await wc.write.retryFailedRefunds([[alice.account.address]]);
  assert.equal(await wc.read.failedRefundCount(), 1n);
  await hap.write.setBlockedRecipient([owner.account.address]);
  await wc.write.retryFailedRefunds([[alice.account.address]]);
  assert.equal(await wc.read.failedRefundCount(), 0n);
  assert.equal(await wc.read.registeredPlayerCount(), 0n);
  assert.equal(await hap.read.balanceOf([alice.account.address]), 100n);
  assert.equal(await hap.read.balanceOf([wc.address]), 50n);
});

it("audit regression: stopped tournaments cannot reopen registration or accept fees", async () => {
  const { viem } = await network.connect();
  const [owner, alice] = await viem.getWalletClients();
  const client = await viem.getPublicClient();
  const hap = await viem.deployContract("MockERC20");
  const profile = await viem.deployContract("MockHeroArenaProfile");
  const wc = await viem.deployContract("HeroArenaTournamentV1");
  await wc.write.initialize([owner.account.address, hap.address, profile.address, 128n]);
  await wc.write.updateRegistrationFee([100n]);
  await wc.write.grantRole([keccak256(toBytes("LIQUIDATOR_ROLE")), owner.account.address]);
  await wc.write.stopCreateBattle();
  await assert.rejects(wc.write.setRegisterDeadline([(await client.getBlock()).timestamp + 100n]), /Battle creation permanently stopped/);
  assert.equal(await wc.read.isRegistrationOpen(), false);
  await profile.write.setRegistered([alice.account.address, true]);
  await hap.write.mint([alice.account.address, 100n]);
  await hap.write.approve([wc.address, 100n], { account: alice.account });
  await assert.rejects(wc.write.registerTournament([100n], { account: alice.account }), /Registration is closed/);
  await assert.rejects(wc.write.addRegisterPlayerAddresses([[alice.account.address]]), /Registration is closed/);
  assert.equal(await hap.read.balanceOf([alice.account.address]), 100n);
  assert.equal(await wc.read.registeredPlayerCount(), 0n);
});

it("audit regression: rejects invalid dependencies through direct initialization and factory deployment", async () => {
  const { viem } = await network.connect();
  const [owner, eoa] = await viem.getWalletClients();
  const hap = await viem.deployContract("MockERC20");
  const profile = await viem.deployContract("MockHeroArenaProfile");
  const zero = "0x0000000000000000000000000000000000000000" as const;
  for (const [token, profileAddress, reason] of [
    [zero, profile.address, /HAP token must be a contract/],
    [eoa.account.address, profile.address, /HAP token must be a contract/],
    [hap.address, zero, /Profile must be a contract/],
    [hap.address, eoa.account.address, /Profile must be a contract/],
    [profile.address, profile.address, /Invalid HAP token interface/],
    [hap.address, hap.address, /Invalid Profile interface/],
  ] as const) {
    const wc = await viem.deployContract("HeroArenaTournamentV1");
    await assert.rejects(wc.write.initialize([owner.account.address, token, profileAddress, 128n]), reason);
    await wc.write.initialize([owner.account.address, hap.address, profile.address, 128n]);
    await wc.write.updateRegistrationFee([100n]);
  await wc.write.grantRole([keccak256(toBytes("LIQUIDATOR_ROLE")), owner.account.address]);
    assert.equal((await wc.read.owner()).toLowerCase(), owner.account.address.toLowerCase());
    await assert.rejects(viem.deployContract("HeroArenaTournamentDeployerV1", [token, profileAddress]));
  }
});

it("audit regression: transfer-tax registration rolls back tokens, allowance and registration", async () => {
  const { viem } = await network.connect();
  const [owner, alice] = await viem.getWalletClients();
  const client = await viem.getPublicClient();
  const hap = await viem.deployContract("MockFeeOnTransferERC20");
  const profile = await viem.deployContract("MockHeroArenaProfile");
  const wc = await viem.deployContract("HeroArenaTournamentV1");
  await wc.write.initialize([owner.account.address, hap.address, profile.address, 128n]);
  await wc.write.updateRegistrationFee([100n]);
  await wc.write.grantRole([keccak256(toBytes("LIQUIDATOR_ROLE")), owner.account.address]);
  await wc.write.setRegisterDeadline([(await client.getBlock()).timestamp + 100n]);
  await profile.write.setRegistered([alice.account.address, true]);
  await hap.write.mint([alice.account.address, 100n]);
  await hap.write.approve([wc.address, 100n], { account: alice.account });
  await assert.rejects(wc.write.registerTournament([100n], { account: alice.account }), /Registration fee not received in full/);
  assert.equal(await hap.read.balanceOf([alice.account.address]), 100n);
  assert.equal(await hap.read.balanceOf([wc.address]), 0n);
  assert.equal(await hap.read.allowance([alice.account.address, wc.address]), 100n);
  assert.equal(await wc.read.registeredPlayerCount(), 0n);
  assert.equal(await wc.read.registrationPlayerCount(), 0n);
  assert.equal(await wc.read.registeredPlayerAddresses([alice.account.address]), false);
  assert.equal(await wc.read.paidFee([alice.account.address]), 0n);
});

it("audit regression: resuming before the first battle cannot prematurely stop creation or lock fees", async () => {
  const { viem } = await network.connect();
  const [owner, alice, bob] = await viem.getWalletClients();
  const client = await viem.getPublicClient();
  const hap = await viem.deployContract("MockRefundERC20");
  const profile = await viem.deployContract("MockHeroArenaProfile");
  const wc = await viem.deployContract("HeroArenaTournamentV1");
  await wc.write.initialize([owner.account.address, hap.address, profile.address, 128n]);
  await wc.write.updateRegistrationFee([100n]);
  await wc.write.grantRole([keccak256(toBytes("LIQUIDATOR_ROLE")), owner.account.address]);
  await wc.write.setRegisterDeadline([(await client.getBlock()).timestamp + 100n]);
  for (const player of [alice, bob]) {
    await profile.write.setRegistered([player.account.address, true]);
    await hap.write.mint([player.account.address, 100n]);
    await hap.write.approve([wc.address, 100n], { account: player.account });
    await wc.write.registerTournament([100n], { account: player.account });
  }
  await wc.write.startRefundAll();
  await hap.write.setBlockedRecipient([alice.account.address]);
  await wc.write.processRefunds([1n]);
  await hap.write.setBlockedRecipient([bob.account.address]);
  await wc.write.processRefunds([1n]);
  assert.equal(await wc.read.registeredPlayerCount(), 2n);
  await wc.write.resumeAllBattles();
  await assert.rejects(wc.write.stopCreateBattle(), /Some players have no battle/);
  assert.equal(await wc.read.getBattleCount(), 0n);
  assert.equal(await wc.read.battlesResumed(), true);
  assert.equal(await wc.read.battleCreationStopped(), false);
  assert.equal(await wc.read.canWithdrawHap(), false);
  await assert.rejects(wc.write.processRefunds([100n]), /Battles resumed/);
  await assert.rejects(wc.write.retryFailedRefunds([[alice.account.address]]), /Battles resumed/);
  await assert.rejects(wc.write.claimFee([200n]), /HAP withdrawal conditions not met/);
  await wc.write.createBattle([alice.account.address, bob.account.address]);
  await wc.write.stopCreateBattle();
  assert.equal(await wc.read.canWithdrawHap(), true);
  await wc.write.claimFee([200n]);
  assert.equal(await hap.read.balanceOf([wc.address]), 0n);
});
