import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("HeroArenaMiningFactoryV3Module", (m) => {
  // NOTICE: No need deploy HeroArenaAvatars independently
  const factory = m.contract("HeroArenaMiningFactoryV3", ["0x4d46228f72de5f3f02418af796d4ff2c1ea03f72", "0x15D1130F633eD5C3ae68F9EE7205B0573527e434", 500000000000000000000n]);

  // m.call(factory, "updateNFTPrice", [500000000000000000000]);

  // m.call(factory, "updateAvailableClaim", [true]);
  
  return { factory };
});

// 部署 V3，传入现有 HAP、Avatar 地址和价格。
// V2 owner 调用 proposeNFTContractOwnership(V3)。
// V3 owner 调用 acceptAvatarOwnershipFromFactory(V2)。
// 确认 Avatar owner 已变成 V3。
// 调用 setAvatarJson()。
// 检查 60-119 元数据。
// 小额测试铸造。
// 最后调用 updateAvailableClaim(true)。