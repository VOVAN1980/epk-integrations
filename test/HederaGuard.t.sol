// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {EPKVault} from "epk/v2/EPKVault.sol";
import {EPKVaultFactory} from "epk/v2/EPKVaultFactory.sol";
import {EPKRegistry} from "epk/v2/EPKRegistry.sol";

import {CompositeGuard} from "epk/v2/guards/CompositeGuard.sol";

import {HederaGuard} from "../contracts/hedera/HederaGuard.sol";

/// HTS token stand-in: an ERC-20 whose balances the HTS stand-in can move and approve, like a real HTS token
/// whose ERC-20 facade and the 0x167 system contract share one ledger.
contract FakeHtsToken is ERC20 {
    constructor() ERC20("Hedera Demo USD", "hUSD") {
        _mint(msg.sender, 1_000_000e6);
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function associate() external pure returns (uint256) {
        return 22;
    }

    function htsMove(address from, address to, uint256 amount) external {
        require(msg.sender == address(0x167), "only HTS");
        _transfer(from, to, amount);
    }

    function htsApprove(address owner, address spender, uint256 amount) external {
        require(msg.sender == address(0x167), "only HTS");
        _approve(owner, spender, amount);
    }
}

/// Stand-in for the Hedera Token Service system contract (0x167): same selectors, response code 22 = SUCCESS. Like the
/// real one it answers a transfer it cannot make with another code (here 178) and does not revert.
contract FakeHts {
    mapping(address => mapping(address => bool)) public associated;

    function associateToken(address account, address token) external returns (int64) {
        associated[account][token] = true;
        return 22;
    }

    function associateTokens(address account, address[] calldata tokens) external returns (int64) {
        for (uint256 i = 0; i < tokens.length; i++) {
            associated[account][tokens[i]] = true;
        }
        return 22;
    }

    function transferToken(address token, address from, address to, int64 amount) external returns (int64) {
        require(msg.sender == from, "sender");
        if (FakeHtsToken(token).balanceOf(from) < uint256(int256(amount))) return 178; // INSUFFICIENT_TOKEN_BALANCE
        FakeHtsToken(token).htsMove(from, to, uint256(int256(amount)));
        return 22;
    }

    /// HTS approve: an allowance on the token's own ledger, granted by the caller
    function approve(address token, address spender, uint256 amount) external returns (int64, bool) {
        FakeHtsToken(token).htsApprove(msg.sender, spender, amount);
        return (22, true);
    }
}

/// Stand-in for the Exchange Rate system contract (0x168) at a fixed rate: 30,000 HBAR = 144,192 cents.
contract FakeExchangeRate {
    uint256 public hbarEquiv = 30_000;
    uint256 public centEquiv = 144_192;

    function tinycentsToTinybars(uint256 tinycents) external view returns (uint256) {
        return tinycents * hbarEquiv / centEquiv;
    }
}

/// Stand-in for the Hedera Account Service (0x16a).
contract FakeAccountService {
    mapping(address => mapping(address => int256)) public hbarAllowance;

    function hbarApprove(address owner, address spender, int256 amount) external returns (int64) {
        hbarAllowance[owner][spender] = amount;
        return 22;
    }
}

/// A real EPK vault (ibiti-epk-core 2.4.2, unchanged) guarded by HederaGuard. Hedera's system contracts are
/// replaced by stand-ins with the same addresses and selectors; the live run on Hedera testnet uses the real ones.
contract HederaGuardTest is Test {
    address constant HTS = address(0x167);
    address constant RATE = address(0x168);
    address constant HAS = address(0x16a);

    uint256 constant OP_PK = 0x0F;
    uint256 constant CAP_CENTS = 500; // $5 of HBAR per batch
    uint256 constant ONE_HBAR = 1e8; // tinybars

    EPKVault vault;
    HederaGuard guard;
    FakeHtsToken token;
    FakeHtsToken unlisted;
    FakeHtsToken untracked; // the guard lists it, the vault does not track it
    uint256 pid;
    uint256 pidNoGuard;

    address admin = makeAddr("admin");
    address shop = makeAddr("shop"); // an allowlisted destination
    address thief = makeAddr("thief");

    function setUp() public {
        vm.etch(HTS, address(new FakeHts()).code);
        vm.etch(RATE, address(new FakeExchangeRate()).code);
        vm.store(RATE, bytes32(uint256(0)), bytes32(uint256(30_000)));
        vm.store(RATE, bytes32(uint256(1)), bytes32(uint256(144_192)));
        vm.etch(HAS, address(new FakeAccountService()).code);

        token = new FakeHtsToken();
        unlisted = new FakeHtsToken();
        untracked = new FakeHtsToken();
        address[] memory listed = new address[](2);
        (listed[0], listed[1]) = (address(token), address(untracked));
        guard = new HederaGuard(listed, CAP_CENTS);

        EPKVault impl = new EPKVault();
        EPKRegistry registry = new EPKRegistry(makeAddr("registryOwner"), address(impl), address(0));
        EPKVaultFactory factory = new EPKVaultFactory(address(impl), address(registry));
        address[] memory g = new address[](2);
        g[0] = makeAddr("guardian");
        g[1] = makeAddr("guardian2");
        vm.prank(admin);
        vault = EPKVault(payable(factory.createVault(g, 1 days, address(0), bytes32("hedera"))));

        vm.startPrank(admin);
        vault.setAsset(address(0), uint128(10_000 * ONE_HBAR), 1 days, type(uint128).max); // HBAR
        vault.setAsset(address(token), 100_000e6, 1 days, type(uint128).max);
        vault.addDestination(shop);
        pid = vault.createPolicy(vm.addr(OP_PK), 0, uint128(1_000 * ONE_HBAR), address(guard));
        pidNoGuard = vault.createPolicy(vm.addr(OP_PK), 0, uint128(1_000 * ONE_HBAR), address(0));
        for (uint256 k = 0; k < 2; k++) {
            uint256 p = k == 0 ? pid : pidNoGuard;
            vault.setAgent(p, vm.addr(OP_PK), true, 0);
            vault.setCall(p, HTS, FakeHts.associateToken.selector, true);
            vault.setCall(p, HTS, FakeHts.associateTokens.selector, true);
            vault.setCall(p, HTS, FakeHts.transferToken.selector, true);
            vault.setCall(p, HTS, FakeHts.approve.selector, true);
            vault.setCall(p, HAS, FakeAccountService.hbarApprove.selector, true);
            vault.setCall(p, address(token), IERC20.transfer.selector, true);
            vault.setCall(p, address(token), FakeHtsToken.associate.selector, true);
            vault.setCall(p, address(unlisted), FakeHtsToken.associate.selector, true);
            vault.setCall(p, shop, bytes4(0), true); // plain HBAR payments to the shop
            vault.setCall(p, thief, bytes4(0), true);
        }
        vault.finalizeSetup();
        vm.stopPrank();

        vm.deal(address(vault), 1_000 * ONE_HBAR);
        token.transfer(address(vault), 10_000e6);
        untracked.transfer(address(vault), 10_000e6);
    }

    // ------------------------------------------------------------------ helpers

    function _one(address target, uint256 value, bytes memory data) internal pure returns (EPKVault.Call[] memory c) {
        c = new EPKVault.Call[](1);
        c[0] = EPKVault.Call(target, value, data);
    }

    function _sign(uint256 policyId, EPKVault.Call[] memory calls) internal view returns (uint256 deadline, bytes memory sig) {
        deadline = block.timestamp + 1 hours;
        bytes32 d = vault.getExecuteDigest(policyId, vm.addr(OP_PK), calls, vault.nonces(policyId), deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(OP_PK, d);
        sig = abi.encodePacked(r, s, v);
    }

    function _exec(uint256 policyId, EPKVault.Call[] memory calls) internal {
        (uint256 deadline, bytes memory sig) = _sign(policyId, calls);
        vm.prank(vm.addr(OP_PK));
        vault.execute(policyId, calls, deadline, sig, "");
    }

    function _fails(EPKVault.Call[] memory calls, bytes4 selector) internal {
        (uint256 deadline, bytes memory sig) = _sign(pid, calls);
        vm.expectPartialRevert(selector);
        vm.prank(vm.addr(OP_PK));
        vault.execute(pid, calls, deadline, sig, "");
    }

    function _capTinybars() internal pure returns (uint256) {
        return CAP_CENTS * 1e8 * 30_000 / 144_192; // $5 at 30,000 HBAR = $1,441.92
    }

    // ------------------------------------------------------------------ allowed

    function test_associateListedToken_viaHts() public {
        _exec(pid, _one(HTS, 0, abi.encodeCall(FakeHts.associateToken, (address(vault), address(token)))));
        assertTrue(FakeHts(HTS).associated(address(vault), address(token)));
    }

    function test_associateListedToken_viaFacade() public {
        _exec(pid, _one(address(token), 0, abi.encodeCall(FakeHtsToken.associate, ())));
    }

    function test_hbarPayment_withinUsdCap() public {
        uint256 before = shop.balance;
        _exec(pid, _one(shop, 10 * ONE_HBAR, "")); // 10 HBAR ≈ $0.48
        assertEq(shop.balance - before, 10 * ONE_HBAR);
        assertEq(guard.pendingTinybars(address(vault)), 0, "reset after the batch");
        assertEq(guard.maxTinybarsPerBatch(), _capTinybars());
    }

    function test_htsTransfer_toDestination() public {
        _exec(pid, _one(HTS, 0, abi.encodeCall(FakeHts.transferToken, (address(token), address(vault), shop, int64(25e6)))));
        assertEq(token.balanceOf(shop), 25e6);
    }

    function test_erc20Transfer_toDestination() public {
        _exec(pid, _one(address(token), 0, abi.encodeCall(IERC20.transfer, (shop, 5e6))));
        assertEq(token.balanceOf(shop), 5e6);
    }

    // ------------------------------------------------------------------ the gap, without the guard

    /// Without HederaGuard the vault sees only (0x167, approve): the HTS allowance to the thief survives the batch,
    /// and the thief can later take the vault's tokens outside every batch and every limit.
    function test_withoutGuard_htsAllowanceSurvives() public {
        _exec(pidNoGuard, _one(HTS, 0, abi.encodeCall(FakeHts.approve, (address(token), thief, 10_000e6))));
        assertEq(token.allowance(address(vault), thief), 10_000e6);
        vm.prank(thief);
        token.transferFrom(address(vault), thief, 10_000e6);
        assertEq(token.balanceOf(thief), 10_000e6, "vault drained after the batch");
    }

    /// Same for HBAR: an allowance through the Account Service is invisible to the vault.
    function test_withoutGuard_hbarAllowanceSurvives() public {
        _exec(pidNoGuard, _one(HAS, 0, abi.encodeCall(FakeAccountService.hbarApprove, (address(vault), thief, int256(1_000 * ONE_HBAR)))));
        assertEq(FakeAccountService(HAS).hbarAllowance(address(vault), thief), int256(1_000 * ONE_HBAR));
    }

    /// Without the guard, an HTS transfer goes to any address: the vault does not read its arguments.
    function test_withoutGuard_htsTransferToThief() public {
        _exec(pidNoGuard, _one(HTS, 0, abi.encodeCall(FakeHts.transferToken, (address(token), address(vault), thief, int64(100e6)))));
        assertEq(token.balanceOf(thief), 100e6);
    }

    // ------------------------------------------------------------------ attacks, with the guard

    function test_attack_htsApproveToThief() public {
        _fails(_one(HTS, 0, abi.encodeCall(FakeHts.approve, (address(token), thief, 10_000e6))), HederaGuard.HtsCallNotAllowed.selector);
    }

    function test_attack_hbarAllowanceToThief() public {
        _fails(
            _one(HAS, 0, abi.encodeCall(FakeAccountService.hbarApprove, (address(vault), thief, int256(1_000 * ONE_HBAR)))),
            HederaGuard.SystemContractNotAllowed.selector
        );
    }

    function test_attack_htsTransferToThief() public {
        _fails(
            _one(HTS, 0, abi.encodeCall(FakeHts.transferToken, (address(token), address(vault), thief, int64(100e6)))),
            HederaGuard.RecipientNotAllowed.selector
        );
    }

    function test_attack_htsTransferFromSomeoneElse() public {
        _fails(
            _one(HTS, 0, abi.encodeCall(FakeHts.transferToken, (address(token), shop, address(vault), int64(1)))),
            HederaGuard.AccountNotVault.selector
        );
    }

    function test_attack_hbarAboveUsdCap() public {
        _fails(_one(shop, 200 * ONE_HBAR, ""), HederaGuard.HbarAboveUsdCap.selector); // 200 HBAR ≈ $9.6 > $5
    }

    function test_attack_hbarSplitAcrossCalls() public {
        EPKVault.Call[] memory c = new EPKVault.Call[](2);
        c[0] = EPKVault.Call(shop, 60 * ONE_HBAR, "");
        c[1] = EPKVault.Call(shop, 60 * ONE_HBAR, ""); // 120 HBAR ≈ $5.8 in one batch
        _fails(c, HederaGuard.HbarAboveUsdCap.selector);
    }

    function test_attack_associateUnlistedToken() public {
        _fails(
            _one(HTS, 0, abi.encodeCall(FakeHts.associateToken, (address(vault), address(unlisted)))),
            HederaGuard.TokenNotAllowed.selector
        );
        _fails(_one(address(unlisted), 0, abi.encodeCall(FakeHtsToken.associate, ())), HederaGuard.UnsupportedCall.selector);
    }

    function test_attack_associateForAnotherAccount() public {
        _fails(
            _one(HTS, 0, abi.encodeCall(FakeHts.associateToken, (thief, address(token)))), HederaGuard.AccountNotVault.selector
        );
    }

    function test_attack_associateManyWithOneUnlisted() public {
        address[] memory t = new address[](2);
        (t[0], t[1]) = (address(token), address(unlisted));
        _fails(_one(HTS, 0, abi.encodeCall(FakeHts.associateTokens, (address(vault), t))), HederaGuard.TokenNotAllowed.selector);
    }

    function test_guardRefusesDirectly_hbarWithCalldata() public {
        // HBAR sent together with a contract call is refused: payments must be plain transfers
        vm.expectRevert(abi.encodeWithSelector(HederaGuard.NativeWithCall.selector, address(token)));
        vm.prank(address(vault));
        guard.validate(pid, address(0), address(0), address(token), ONE_HBAR, abi.encodeCall(IERC20.transfer, (shop, 1)));
    }

    function test_guardRefusesDirectly_otherHtsCalls() public {
        // cryptoTransfer, mint, wipe, key updates...: every other 0x167 selector
        bytes4[3] memory sels = [bytes4(0x0e71804f), bytes4(0xe0f4059a), bytes4(0x9790686d)];
        for (uint256 i = 0; i < sels.length; i++) {
            vm.expectRevert(abi.encodeWithSelector(HederaGuard.HtsCallNotAllowed.selector, sels[i]));
            vm.prank(address(vault));
            guard.validate(pid, address(0), address(0), HTS, 0, abi.encodePacked(sels[i], bytes32(0)));
        }
    }

    function test_guardRefusesDirectly_unknownContract() public {
        vm.expectRevert(abi.encodeWithSelector(HederaGuard.UnsupportedCall.selector, thief, bytes4(0x12345678)));
        vm.prank(address(vault));
        guard.validate(pid, address(0), address(0), thief, 0, hex"12345678");
    }

    // ------------------------------------------------------------------ rule set 2 (2026-12-25)

    function _hts(FakeHtsToken t, address to, uint256 amount) internal view returns (bytes memory) {
        return abi.encodeCall(FakeHts.transferToken, (address(t), address(vault), to, int64(uint64(amount))));
    }

    /// Anyone may call `validateFor`. Before, one such call by a stranger filled the vault's HBAR counter, and the
    /// vault could pay no HBAR any more.
    function test_attack_strangerFillsTheHbarCounter() public {
        uint256 cap = guard.maxTinybarsPerBatch();
        vm.prank(thief);
        guard.validateFor(address(vault), 0, address(0), address(0), shop, cap, "");
        assertEq(guard.pendingTinybars(address(vault)), 0, "the vault's own counter is untouched");
        _exec(pid, _one(shop, 10 * ONE_HBAR, ""));
        assertEq(shop.balance, 10 * ONE_HBAR);
    }

    /// The same with the guard inside a CompositeGuard, where the composite is the caller.
    function test_attack_strangerFillsTheCounterBehindAComposite() public {
        address[] memory kids = new address[](1);
        kids[0] = address(guard);
        CompositeGuard both = new CompositeGuard(kids, new bool[](1));
        uint256 cap = guard.maxTinybarsPerBatch();
        vm.prank(thief);
        guard.validateFor(address(vault), 0, address(0), address(0), shop, cap, "");
        vm.startPrank(address(vault));
        both.validate(0, address(0), address(0), shop, cap, "");
        vm.expectPartialRevert(HederaGuard.HbarAboveUsdCap.selector); // the vault's own spending still counts
        both.validate(0, address(0), address(0), shop, 1, "");
        both.afterBatch(0);
        both.validate(0, address(0), address(0), shop, cap, "");
        vm.stopPrank();
    }

    /// HTS answers a transfer it cannot make with a code. The vault does not read it, so the guard looks at the balance.
    function test_failedHtsTransferFailsTheBatch() public {
        _fails(_one(HTS, 0, _hts(token, shop, 10_001e6)), HederaGuard.TransferNotMade.selector);
        // also when another payment of the same batch went through
        EPKVault.Call[] memory c = new EPKVault.Call[](2);
        c[0] = EPKVault.Call(address(token), 0, abi.encodeCall(IERC20.transfer, (shop, 6_000e6)));
        c[1] = EPKVault.Call(HTS, 0, _hts(token, shop, 6_000e6));
        _fails(c, HederaGuard.TransferNotMade.selector);
        assertEq(token.balanceOf(shop), 0);
    }

    function test_twoTransfersInOneBatch() public {
        EPKVault.Call[] memory c = new EPKVault.Call[](2);
        c[0] = EPKVault.Call(HTS, 0, _hts(token, shop, 25e6));
        c[1] = EPKVault.Call(address(token), 0, abi.encodeCall(IERC20.transfer, (shop, 5e6)));
        _exec(pid, c);
        assertEq(token.balanceOf(shop), 30e6);
        _exec(pid, _one(HTS, 0, _hts(token, shop, 1e6))); // nothing is left over from the batch before
        assertEq(token.balanceOf(shop), 31e6);
    }

    /// A token without a limit in the vault must not leave through the Token Service either.
    function test_attack_untrackedTokenThroughHts() public {
        _fails(_one(HTS, 0, _hts(untracked, shop, 10_000e6)), HederaGuard.NotTracked.selector);
    }

    /// A tracked token stays inside the vault's limit on this way too.
    function test_attack_htsTransferAboveTheLimit() public {
        token.transfer(address(vault), 200_000e6);
        _fails(_one(HTS, 0, _hts(token, shop, 100_001e6)), EPKVault.LimitExceeded.selector);
        assertEq(guard.RULES(), 2);
        assertEq(vault.vaultVersion(), 20_402);
    }
}
