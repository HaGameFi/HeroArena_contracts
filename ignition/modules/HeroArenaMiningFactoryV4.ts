import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("HeroArenaMiningFactoryV4Module", (m) => {
  // NOTICE: No need deploy HeroArenaAvatars independently
  const factory = m.contract("HeroArenaMiningFactoryV4", ["0x55d398326f99059fF775485246999027B3197955", "0x15D1130F633eD5C3ae68F9EE7205B0573527e434", 200000000000000000n]);

  // m.call(factory, "updateNFTPrice", [500000000000000000000]);

  // m.call(factory, "updateAvailableClaim", [true]);
  
  return { factory };
});

// 部署 V4，传入现有 USDT、Avatar 地址和价格。
// V3 owner 调用 proposeNFTContractOwnership(V4)。
// V4 owner 调用 acceptAvatarOwnershipFromFactory(V3)。
// 确认 Avatar owner 已变成 V4。
// 调用 setAvatarJson()。
// 检查 60-119 元数据。
// 小额测试铸造。
// 最后调用 updateAvailableClaim(true)。