import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("HeroArenaTournamentDeployerV1Module", (m) => {
  const deployer = m.contract("HeroArenaTournamentDeployerV1", ["0x55d398326f99059fF775485246999027B3197955", "0xC9A37d565E6bb0F5EE5A5071F57F2f100D5dB621"]);

  return { deployer };
});