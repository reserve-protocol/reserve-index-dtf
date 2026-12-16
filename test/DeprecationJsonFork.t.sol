// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import { IAccessControlEnumerable } from "@openzeppelin/contracts/access/extensions/IAccessControlEnumerable.sol";

import { DEFAULT_ADMIN_ROLE } from "./base/BaseDeprecationForkTest.sol";
import { PendingDeprecations } from "./base/PendingDeprecations.sol";

/// @dev The fee surface of 4.0.0 and 5.0.0 Folios
interface IPreV6Folio {
    function daoFeeRegistry() external view returns (address);
    function daoPendingFeeShares() external view returns (uint256);
    function feeRecipientsPendingFeeShares() external view returns (uint256);
    function distributeFees() external;
    function poke() external;
}

interface IFeeRegistry {
    function roleRegistry() external view returns (address);
    function setTokenFeeFloor(address fToken, uint256 feeFloor) external;
}

/**
 * @notice Validates a generated proposal JSON before it is submitted to the Safe.
 * @dev Decodes the propose() calldata out of the committed JSON, checks the action set against live
 *      onchain state, then executes those exact actions as the owner timelock. Once a proposal is
 *      onchain, DeprecationProposalFork takes over and runs it through the Governor instead.
 */
abstract contract DeprecationJsonForkTest is PendingDeprecations {
    DTFConfig internal cfg;

    address internal ownerGovernor;
    string internal jsonPath;

    /// @dev Set for Folios below 6.0.0, whose deprecateFolio() leaves the TVL fee running
    bool internal mustDropTvlFee;

    function test_deprecationFromJson_fork() public {
        (
            address to,
            uint256 chainId,
            address[] memory targets,
            uint256[] memory values,
            bytes[] memory calldatas,
            string memory description
        ) = _loadProposalJson(jsonPath);

        assertEq(chainId, block.chainid, string.concat(cfg.symbol, ": JSON chainId mismatch"));
        assertEq(to, ownerGovernor, string.concat(cfg.symbol, ": JSON does not target the owner governor"));
        assertEq(description, string.concat("Deprecate ", cfg.symbol, " Index DTF"));

        _assertLiveAndGoverned(cfg);
        _assertProxyAdminOwned(cfg);
        _assertDeprecationActions(cfg, targets, values, calldatas);
        assertEq(_dropsTvlFee(calldatas), mustDropTvlFee, string.concat(cfg.symbol, ": setTVLFee mismatch"));

        _executeAsTimelock(cfg, targets, values, calldatas);

        _assertRedemptionOnlyMode(cfg);
        _assertProxyAdminRenounced(cfg);

        if (mustDropTvlFee) {
            _assertFeeRecipientsEarnNothing();
            _assertRedeemSurvivesZeroFeeFloor();
        }
    }

    /// @dev The dust TVL fee sits below the DAO fee floor, so the whole fee goes to the DAO
    function _assertFeeRecipientsEarnNothing() internal {
        IPreV6Folio folio = IPreV6Folio(cfg.folio);
        folio.distributeFees();

        uint256 daoBefore = folio.daoPendingFeeShares();

        vm.warp(block.timestamp + 30 days);
        folio.poke();

        assertEq(folio.feeRecipientsPendingFeeShares(), 0, string.concat(cfg.symbol, ": fee recipients still earn"));
        assertGt(folio.daoPendingFeeShares(), daoBefore, string.concat(cfg.symbol, ": DAO fee floor not accruing"));
    }

    /// @dev Below 6.0.0, a zero TVL fee plus a zero fee floor underflows in fee accounting from the next day
    ///      boundary on. The dust TVL fee must keep redeem() alive if the registry owner ever zeroes the floor.
    function _assertRedeemSurvivesZeroFeeFloor() internal {
        IFeeRegistry registry = IFeeRegistry(IPreV6Folio(cfg.folio).daoFeeRegistry());
        address registryOwner = IAccessControlEnumerable(registry.roleRegistry()).getRoleMember(DEFAULT_ADMIN_ROLE, 0);

        vm.prank(registryOwner);
        registry.setTokenFeeFloor(cfg.folio, 0);

        vm.warp(block.timestamp + 2 days);
        _assertRedeemStillWorks(cfg);
    }
}

contract DeprecationJsonFork_BED is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_MAINNET", string("mainnet")), 25739000);

        PendingDTF memory dtf = _bed();
        cfg = dtf.cfg;
        ownerGovernor = dtf.governor;
        jsonPath = dtf.jsonPath;
    }
}

contract DeprecationJsonFork_SMEL is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_MAINNET", string("mainnet")), 25739000);

        PendingDTF memory dtf = _smel();
        cfg = dtf.cfg;
        ownerGovernor = dtf.governor;
        jsonPath = dtf.jsonPath;
    }
}

contract DeprecationJsonFork_VLONE is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_BASE", string("base")), 51905275);

        address[] memory launchers = new address[](2);
        launchers[0] = 0x10C7a322466ABA50f3802D81418C322C7C7565e4;
        launchers[1] = 0x7DaAf7Bc2eE8bf4C0ac7f37E6b6cfaEB3ed9a868;

        cfg = DTFConfig({
            symbol: "VLONE",
            folio: 0xe00CFa595841fb331105b93C19827797C925E3E4,
            ownerTimelock: 0x7E60Fb1B6cA70B5B9A554bAAd83e1CE94b0710CC,
            tradingTimelock: 0xE9CdD5f7CE534D77b96aaB2716EF895afCBf51c3,
            auctionLaunchers: launchers,
            proxyAdmin: 0x17747f766e375a73959EBc0dBc623A174D4DB317,
            stakingVault: 0xBA06d11C94cb68F0A58087eDfb843f4b3CCf46Ab
        });

        ownerGovernor = 0xA4556436cc4547F07DC3E61474Ae5E839fF3D150;
        jsonPath = "script/deprecation/proposals/deprecate-VLONE.json";
    }
}

contract DeprecationJsonFork_MVTT10F is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_BASE", string("base")), 51905275);

        address[] memory launchers = new address[](3);
        launchers[0] = 0xD8B0F4e54a8dac04E0A57392f5A630cEdb99C940;
        launchers[1] = 0x6f1D6b86d4ad705385e751e6e88b0FdFDBAdf298;
        launchers[2] = 0x7DaAf7Bc2eE8bf4C0ac7f37E6b6cfaEB3ed9a868;

        cfg = DTFConfig({
            symbol: "MVTT10F",
            folio: 0xe8b46b116D3BdFA787CE9CF3f5aCC78dc7cA380E,
            ownerTimelock: 0xcb487bf3406e66715e327EddBa62Ba510CAc871b,
            tradingTimelock: 0x0c98Dd13D07e4A7eaED952c7E6141bA5c82A344d,
            auctionLaunchers: launchers,
            proxyAdmin: 0xBe278Be45C265A589BD0bf8cDC6C9e5a04B3397D,
            stakingVault: 0x3D72D6E8a5829d02F0153dbBFE71b8D4f5C3B45D
        });

        ownerGovernor = 0x3d14EE40A64F30F3a3515FCA9Cf6787aCA1925b5;
        jsonPath = "script/deprecation/proposals/deprecate-MVTT10F.json";
    }
}

contract DeprecationJsonFork_DFX is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_MAINNET", string("mainnet")), 26644300);

        address[] memory launchers = new address[](3);
        launchers[0] = 0xE86399fE6d7007FdEcb08A2ee1434Ee677a04433;
        launchers[1] = 0xC6625129C9df3314a4dd604845488f4bA62F9dB8;
        launchers[2] = 0x7DaAf7Bc2eE8bf4C0ac7f37E6b6cfaEB3ed9a868;

        cfg = DTFConfig({
            symbol: "DFX",
            folio: 0x188D12Eb13a5Eadd0867074ce8354B1AD6f4790b,
            ownerTimelock: 0x978d0c3e7e37b04972b9466D0ef989271c472560,
            tradingTimelock: 0xd2Ee1058112585154DC91C957ce1620563c51396,
            auctionLaunchers: launchers,
            proxyAdmin: 0x0e3B2EF9701d5Ef230CB67Ee8851bA3071cf557C,
            stakingVault: 0x3676Df5d38C18c1bd79CB3FA0a23350Fa83AE219
        });

        ownerGovernor = 0x404859dE65229b7596Fe58784b6572bB3732DfAc;
        jsonPath = "script/deprecation/proposals/deprecate-DFX.json";
        mustDropTvlFee = true;
    }
}

contract DeprecationJsonFork_DGI is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_MAINNET", string("mainnet")), 26644300);

        address[] memory launchers = new address[](3);
        launchers[0] = 0xf163D77B8EfC151757fEcBa3D463f3BAc7a4D808;
        launchers[1] = 0x6f1D6b86d4ad705385e751e6e88b0FdFDBAdf298;
        launchers[2] = 0x7DaAf7Bc2eE8bf4C0ac7f37E6b6cfaEB3ed9a868;

        cfg = DTFConfig({
            symbol: "DGI",
            folio: 0x9a1741E151233a82Cf69209A2F1bC7442B1fB29C,
            ownerTimelock: 0xC6b213C767c038096C8B6B0769d29E50A6364df2,
            tradingTimelock: 0x910b4D1060004Ed035D6aa6D4768a76aA8D8d8D2,
            auctionLaunchers: launchers,
            proxyAdmin: 0xe24e3DBBEd0db2a9aC2C1d2EA54c6132Dce181b7,
            stakingVault: 0xc58FB246B97686DeFdDfe2dB7AD1637cFCE17f85
        });

        ownerGovernor = 0xDd36672d48caA6c8c45E49e83DB266568446EEfe;
        jsonPath = "script/deprecation/proposals/deprecate-DGI.json";
        mustDropTvlFee = true;
    }
}

contract DeprecationJsonFork_BGCI is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_BASE", string("base")), 71258500);

        address[] memory launchers = new address[](3);
        launchers[0] = 0xD8B0F4e54a8dac04E0A57392f5A630cEdb99C940;
        launchers[1] = 0x6f1D6b86d4ad705385e751e6e88b0FdFDBAdf298;
        launchers[2] = 0x7DaAf7Bc2eE8bf4C0ac7f37E6b6cfaEB3ed9a868;

        cfg = DTFConfig({
            symbol: "BGCI",
            folio: 0x23418De10d422AD71C9D5713a2B8991a9c586443,
            ownerTimelock: 0xAffCcd6c940178aD93DC31A9effF50eB7C700Fd8,
            tradingTimelock: 0x3A1f432aD1F1a2012b2CdB2945Aa0DE7C5a26abA,
            auctionLaunchers: launchers,
            proxyAdmin: 0x2330a29DE3238b07b4a1Db70a244A25b8f21ab91,
            stakingVault: 0xa276907d6b8BCAf7d240B51E977a694B53db8fb4
        });

        ownerGovernor = 0x858c2C08B4984AD4f045F8Bf6D85B916b723ed5b;
        jsonPath = "script/deprecation/proposals/deprecate-BGCI.json";
        mustDropTvlFee = true;
    }
}

contract DeprecationJsonFork_CLX is DeprecationJsonForkTest {
    function setUp() public {
        vm.createSelectFork(vm.envOr("FORK_RPC_BASE", string("base")), 71258500);

        address[] memory launchers = new address[](2);
        launchers[0] = 0xD8B0F4e54a8dac04E0A57392f5A630cEdb99C940;
        launchers[1] = 0x7DaAf7Bc2eE8bf4C0ac7f37E6b6cfaEB3ed9a868;

        cfg = DTFConfig({
            symbol: "CLX",
            folio: 0x44551CA46Fa5592bb572E20043f7C3D54c85cAD7,
            ownerTimelock: 0xd70C7bc924DA9bedcf31D35C5fb65582e9Ad0cBF,
            tradingTimelock: 0x8F288a46681AF76512353a296edD389945faEeDA,
            auctionLaunchers: launchers,
            proxyAdmin: 0x4472F1f3aD832Bed3FDeF75ace6540c2f3E5a187,
            stakingVault: 0x25Defe25EAe15C0F3380fFa7D338A5FDc377666B
        });

        ownerGovernor = 0x1C58617D79daeE2F51DA6c98186334431D338721;
        jsonPath = "script/deprecation/proposals/deprecate-CLX.json";
        mustDropTvlFee = true;
    }
}
