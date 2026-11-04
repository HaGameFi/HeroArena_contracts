import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("HeroArenaMiningBattleFieldV2Module", (m) => {
  // Reuse the existing HeroArenaBattleFields contract. After deploying V2,
  // transfer that contract's ownership to V2 and call initializeBattleFields()
  // before enabling claims.
  const factory = m.contract("HeroArenaMiningBattleFieldV2", ["0x55d398326f99059fF775485246999027B3197955", "0x86e42E79F0d34804b719bBDD46E02EcCe12827a3", 500000000000000000n]);

  // m.call(factory, "updateNFTPrice", [500000000000000000n]);

  // m.call(factory, "updateAvailableClaim", [true]);
  
  return { factory };
});
