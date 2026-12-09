import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("HeroArenaMiningStationV2Module", (m) => {
  // Reuse the existing HeroArenaFrames contract. After deploying V1,
  // transfer that contract's ownership to V1 and call initializeBattleFields()
  // before enabling claims.
  const station = m.contract("HeroArenaMiningStationV2", ["0x55d398326f99059fF775485246999027B3197955", "0x44CE8a60fDd2c8cFAA32705dD0D3f2b8b567469f", 0n]);

  //m.call(station, "updateNFTPrice", [200000000000000000000000n]);

  // m.call(station, "updateAvailableClaim", [true]);
  
  return { station };
});
