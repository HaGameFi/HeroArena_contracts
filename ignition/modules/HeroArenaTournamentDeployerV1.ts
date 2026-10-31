import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("HeroArenaTournamentDeployerV1Module", (m) => {
  const deployer = m.contract("HeroArenaTournamentDeployerV1", ["0x4d46228f72de5f3f02418af796d4ff2c1ea03f72", 1500000000000000000000n, "0xC9A37d565E6bb0F5EE5A5071F57F2f100D5dB621"]);

  return { deployer };
});