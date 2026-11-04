import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("HapTimelockModule", (m) => {
  // Default: 48-hour delay; the deployer can propose, cancel, and execute.
  // Update these constructor parameters before deploying to mainnet.
  const minDelay = m.getParameter("minDelay", 172800);
  const proposers = ["0x81C00e62764551888861736E0C0f40e6E92001AC", "0x43262ea12B3285fFE3f684998D2D13840c51A6c3"];
  const executors = ["0x81C00e62764551888861736E0C0f40e6E92001AC", "0x43262ea12B3285fFE3f684998D2D13840c51A6c3"];
  // No external admin: role changes must go through the timelock itself.
  const admin = m.getParameter("admin", "0x02334708A7069993fe7f14cdbfC9863AcF3598C4");

  // HapTimelock.sol currently declares the contract as ProjectTimelock.
  const timelock = m.contract("ProjectTimelock", [minDelay, proposers, executors, admin]);

  return { timelock };
});
