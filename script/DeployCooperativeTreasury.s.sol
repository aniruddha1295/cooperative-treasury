// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {CooperativeTreasury} from "../src/CooperativeTreasury.sol";

/// @notice Deploys CooperativeTreasury to Base Sepolia. Admin defaults to the deployer unless
///         ADMIN_ADDRESS is set in the environment.
contract DeployCooperativeTreasury is Script {
    function run() external returns (CooperativeTreasury treasury) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address admin = vm.envOr("ADMIN_ADDRESS", deployer);

        vm.startBroadcast(deployerKey);
        treasury = new CooperativeTreasury(admin);
        vm.stopBroadcast();

        console2.log("CooperativeTreasury deployed at:", address(treasury));
        console2.log("Admin:", admin);
    }
}
