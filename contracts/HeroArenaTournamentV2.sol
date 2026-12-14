// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {HeroArenaProfileInterface} from "./interfaces/HeroArenaProfileInterface.sol";
import {TournamentDependencies} from "./libraries/TournamentDependencies.sol";

/**
 * @title HeroArenaTournamentV2
 *
 * @notice Tournament bracket bootstrap. Tournament lifecycle:
 *
 *   1. Registration. While registration is open, any address that meets the
 *      basic conditions (currently: owns a HeroArenaProfile) may register itself
 *      as an eligible player. The owner controls the registration window through
 *      a single cut-off timestamp (see setRegisterDeadline).
 *
 *   2. Battle creation. A liquidator creates an arbitrary number of battles. Each
 *      battle has two seats (player0 / player1) that MUST both be assigned by
 *      the liquidator at creation time to distinct registered players.
 *
 *   3. Settlement. An address holding LIQUIDATOR_ROLE settles a battle by
 *      naming the winner, or closes it as a draw. Both record a terminal result
 *      without paying rewards.
 *
 *   Rewards are funded and distributed entirely outside this contract.
 */
contract HeroArenaTournamentV2 is Ownable, AccessControl, ReentrancyGuard {

    using SafeERC20 for IERC20;

    // Whether it is initialized
    bool private isInitialized;

    // ---------- Roles ----------
    bytes32 public constant LIQUIDATOR_ROLE = keccak256("LIQUIDATOR_ROLE");

    // ---------- External deps ----------
    /// @dev PaymentToken is set once in the constructor and never mutated;
    IERC20 public PaymentToken;
    HeroArenaProfileInterface public HeroArenaProfileSC;

    // Fee of Payment token that a user needs to pay to for registration
    uint256 public registrationFee;

    mapping(address => bool) public registeredPlayerAddresses;
    address[] private _registrationPlayers;
    mapping(address => bool) private _listedPlayer;
    uint256 public registeredPlayerCount;
    /// @notice Maximum registrations, including players added for free by the owner.
    uint256 public maxRegisteredPlayers;
    /// @notice Whether a registered player has been seated in at least one battle.
    mapping(address => bool) public hasParticipatedInBattle;
    uint256 public participatedPlayerCount;

    uint256 public constant MAX_BATCH_SIZE = 100;
    bool public refundsStarted;
    /// @notice Owner has irreversibly ended refunds and resumed battle creation.
    bool public battlesResumed;
    uint256 public refundCursor;
    uint256 public refundPlayerCount;
    uint256 public failedRefundCount;
    mapping(address => bool) public refundFailed;

    /// @dev Sorted player-pair hash => battle ID. Each unordered pair plays once.
    mapping(bytes32 => uint256) private _pairBattleId;

    /// @notice Payment token actually paid by each player at registration time. Refunds use
    ///         this exact amount so a later registrationFee change cannot over- or
    ///         under-pay. 0 for players added via addRegisterPlayerAddresses.
    mapping(address => uint256) public paidFee;

    uint256 public settledBattleCount;
    /// @notice Permanent switch; once set, no new battles can be created.
    bool public battleCreationStopped;

    // ---------- Structs ----------
    struct BattleInfo {
        address player0Address;    // player 0 (left side)
        address player1Address;    // player 1 (right side)
        uint256 createdAt;         // 0 = battle does not exist
        address winner;
        bool isEnded;              // true after a win or draw
        bool isDraw;               // true only when closed without a winner
    }

    // ---------- State ----------
    /// @notice Registration cut-off (unix timestamp) and the sole switch for
    ///         registration. 0 = closed. When non-zero, registration is open until
    ///         block.timestamp reaches it, then auto-closes. Set a future value to
    ///         open registration; set back to 0 to close it immediately.
    uint256 public registerDeadline;

    mapping(uint256 => BattleInfo) private _battles;
    uint256 private _battleCount;

    // ---------- Events ----------
    event RegistrationFeeUpdated(uint256 newFee);
    event RegisterDeadlineUpdated(address indexed owner, uint256 deadline);
    event BattleRegistered(address indexed player);
    event BattleCreated(
        uint256 indexed battleId,
        address indexed creator,
        address player0Address,
        address player1Address
    );
    event BattleEnded(uint256 indexed battleId, address indexed winner);
    event BattleClosed(uint256 indexed battleId);
    event BattleCreationStopped(address indexed owner);
    event FeeClaimed(address indexed owner, uint256 amount);
    event RegistrationRefunded(address indexed player, uint256 amount);
    event RefundSkipped(address indexed player);
    event RefundsStarted(uint256 playerCount);
    event BattlesResumed(address indexed owner, uint256 remainingPlayers);
    event RefundBatchProcessed(uint256 cursor, uint256 total, uint256 failedCount);
    event ExtraTokensRescued(address indexed owner, address indexed token, address indexed to, uint256 amount);

    error AlreadyInitialized();

    // ---------- Constructor ----------
    constructor() Ownable(msg.sender) {

    }

    function initialize(address _adminAddress, address _paymentTokenAddress, address _haProfileAddress, uint256 _maxRegisteredPlayers) public {
        if (isInitialized) {
            revert AlreadyInitialized();
        }

        require(_maxRegisteredPlayers > 1, "Registration limit must be 2 at least");
        TournamentDependencies.validate(_paymentTokenAddress, _haProfileAddress);

        // Owner manages roles; settlement requires a separately granted role.
        _grantRole(DEFAULT_ADMIN_ROLE, _adminAddress);
        transferOwnership(_adminAddress);

        PaymentToken = IERC20(_paymentTokenAddress);
        maxRegisteredPlayers = _maxRegisteredPlayers;
        HeroArenaProfileSC = HeroArenaProfileInterface(_haProfileAddress);

        // Make this contract initialized
        isInitialized = true;
    }

    // =====================================================================
    //                    Ownership / role synchronization
    // =====================================================================

    /**
     * @dev Keep DEFAULT_ADMIN_ROLE in lock-step with Ownable ownership so the
     *      two permission models can never silently diverge. Transferring ownership
     *      moves the admin role to the new owner and revokes it from the old one.
     *      (LIQUIDATOR_ROLE is intentionally independent and is NOT moved.)
     */
    function transferOwnership(address newOwner) public override onlyOwner {
        require(newOwner != address(0), "New owner is zero");
        address previousOwner = owner();
        _grantRole(DEFAULT_ADMIN_ROLE, newOwner);
        if (previousOwner != newOwner) {
            _revokeRole(DEFAULT_ADMIN_ROLE, previousOwner);
        }
        super.transferOwnership(newOwner);
    }

    /**
     * @dev Renouncing ownership must also drop the matching admin role so a
     *      stale DEFAULT_ADMIN_ROLE can't linger after the owner is gone.
     */
    function renounceOwnership() public override onlyOwner {
        _revokeRole(DEFAULT_ADMIN_ROLE, owner());
        super.renounceOwnership();
    }

    // =====================================================================
    //                          Registration
    // =====================================================================

    /**
     * @notice Whether registration is currently open. Open iff a future deadline
     *         is set and not yet reached.
     */
    function isRegistrationOpen() public view returns (bool) {
        return !battleCreationStopped && _battleCount == 0 && !refundsStarted && registerDeadline != 0 && block.timestamp < registerDeadline;
    }

    /**
     * @notice Register the caller as an eligible player.
     * @dev    Basic condition (for now): the caller must own a HeroArenaProfile.
     *         Additional conditions can be layered in later.
     * @param _maxFee Maximum Payment token fee the caller is willing to pay. Pass
     *                `type(uint256).max` to opt out of slippage protection.
     */
    function registerTournament(uint256 _maxFee) external nonReentrant {
        require(isRegistrationOpen(), "Registration is closed");
        require(HeroArenaProfileSC.hasRegistered(msg.sender), "Profile not registered");
        require(!registeredPlayerAddresses[msg.sender], "Already registered");

        uint256 _fee = registrationFee;
        require(_fee <= _maxFee, "Fee exceeds maximum");

        _trackRegistration(msg.sender);
        paidFee[msg.sender] = _fee;

        // Reject transfer-tax/rebasing behavior that would leave refunds underfunded.
        uint256 balanceBefore = PaymentToken.balanceOf(address(this));
        PaymentToken.safeTransferFrom(msg.sender, address(this), _fee);
        uint256 balanceAfter = PaymentToken.balanceOf(address(this));
        require(
            balanceAfter >= balanceBefore && balanceAfter - balanceBefore == _fee,
            "Registration fee not received in full"
        );

        emit BattleRegistered(msg.sender);
    }

    /**
     * @notice Batch-register player addresses as eligible players.
     * @param playerAddresses The player addresses to register.
     * @dev    Owner-only. Skips the zero address and addresses already registered.
     *         Registration must be open and every new player must have a Profile.
     *         An invalid Profile or exceeding the player cap reverts the whole batch.
     *         These players pay no fee
     *         (paidFee stays 0), so they are not entitled to a monetary refund.
     */
    function addRegisterPlayerAddresses(address[] calldata playerAddresses) external onlyOwner {
        require(!refundsStarted, "Refunds started");
        require(isRegistrationOpen(), "Registration is closed");
        uint256 len = playerAddresses.length;
        for (uint256 i = 0; i < len; ) {
            address player = playerAddresses[i];
            if (player != address(0) && !registeredPlayerAddresses[player]) {
                require(HeroArenaProfileSC.hasRegistered(player), "Profile not registered");
                _trackRegistration(player);
                emit BattleRegistered(player);
            }
            unchecked { ++i; }
        }
    }

    /// @dev Keep one entry per address, including free owner-added players.
    function _trackRegistration(address player) internal {
        require(registeredPlayerCount < maxRegisteredPlayers, "Registration limit reached");
        registeredPlayerAddresses[player] = true;
        ++registeredPlayerCount;
        if (!_listedPlayer[player]) {
            _listedPlayer[player] = true;
            _registrationPlayers.push(player);
        }
    }

    /// @notice Close registration and freeze the refund list before any battle.
    /// @dev Battle creation is suspended until the owner calls resumeAllBattles.
    function startRefundAll() external nonReentrant onlyOwner {
        require(_battleCount == 0, "Battle already created");
        require(!refundsStarted, "Refunds already started");
        refundsStarted = true;
        registerDeadline = 0;
        refundPlayerCount = _registrationPlayers.length;
        emit RegisterDeadlineUpdated(msg.sender, 0);
        emit RefundsStarted(refundPlayerCount);
    }

    /// @notice Process the next bounded portion of the frozen registration list.
    function processRefunds(uint256 batchSize) external nonReentrant onlyOwner {
        require(refundsStarted, "Refunds not started");
        require(!battlesResumed, "Battles resumed");
        require(_battleCount == 0, "Battle already created");
        require(batchSize > 0 && batchSize <= MAX_BATCH_SIZE, "Invalid batch size");
        uint256 end = refundCursor + batchSize;
        if (end > refundPlayerCount) end = refundPlayerCount;
        for (uint256 i = refundCursor; i < end; ++i) {
            _attemptRefund(_registrationPlayers[i]);
        }
        refundCursor = end;
        emit RefundBatchProcessed(end, refundPlayerCount, failedRefundCount);
    }

    /// @notice Retry only failed recipients after the initial pass is complete.
    function retryFailedRefunds(address[] calldata players) external nonReentrant onlyOwner {
        require(refundsStarted, "Refunds not started");
        require(!battlesResumed, "Battles resumed");
        require(_battleCount == 0, "Battle already created");
        require(refundCursor == refundPlayerCount, "Initial refunds incomplete");
        require(players.length > 0 && players.length <= MAX_BATCH_SIZE, "Invalid batch size");
        for (uint256 i = 0; i < players.length; ++i) {
            if (refundFailed[players[i]]) _attemptRefund(players[i]);
        }
        emit RefundBatchProcessed(refundCursor, refundPlayerCount, failedRefundCount);
    }

    function _attemptRefund(address player) internal {
        if (!registeredPlayerAddresses[player]) return;
        try this.refundSeat(player) {
            if (refundFailed[player]) {
                refundFailed[player] = false;
                --failedRefundCount;
            }
        } catch {
            if (!refundFailed[player]) {
                refundFailed[player] = true;
                ++failedRefundCount;
            }
            emit RefundSkipped(player);
        }
    }

    /// @notice Irreversibly end refunds and let liquidators seat the remaining players.
    /// @dev Failed refunds do not prevent resuming. Their players remain registered;
    ///      refund failure flags are historical once battles have resumed.
    function resumeAllBattles() external onlyOwner {
        require(refundsStarted, "Refunds not started");
        require(!battlesResumed, "Battles already resumed");
        require(!battleCreationStopped, "Battle creation permanently stopped");
        require(refundCursor == refundPlayerCount, "Initial refunds incomplete");
        require(registeredPlayerCount >= 2, "Not enough remaining players");
        battlesResumed = true;
        emit BattlesResumed(msg.sender, registeredPlayerCount);
    }

    /// @dev Self-call isolates each transfer failure from the remaining refunds.
    function refundSeat(address player) external {
        require(msg.sender == address(this), "Only self");
        uint256 amount = paidFee[player];
        registeredPlayerAddresses[player] = false;
        --registeredPlayerCount;
        paidFee[player] = 0;
        if (amount > 0) {
            PaymentToken.safeTransfer(player, amount);
        }
        emit RegistrationRefunded(player, amount);
    }

    // =====================================================================
    //                          Battle lifecycle
    // =====================================================================

    /// @notice Permanently stop creating battles. Existing battles can still end.
    /// @dev Only allowed once the registration deadline is reached or set to zero.
    /// @dev Closes registration permanently. Once battles exist or refunds have
    ///      ended through resumeAllBattles, every remaining player must have a battle seat.
    ///      Stopping before either transition still allows refunds.
    function stopCreateBattle() external onlyOwner {
        require(!battleCreationStopped, "Battle creation permanently stopped");
        require(
            registerDeadline == 0 || block.timestamp >= registerDeadline,
            "Registration deadline not reached"
        );
        require(
            (_battleCount == 0 && !battlesResumed) || participatedPlayerCount == registeredPlayerCount,
            "Some players have no battle"
        );
        battleCreationStopped = true;
        emit BattleCreationStopped(msg.sender);
    }

    /**
     * @notice Create a new battle. A liquidator decides how many to create.
     * @param _player0Address Designated player0; must be a registered player.
     * @param _player1Address Designated player1; must be a registered player.
     * @dev    Both seats must be assigned at creation time. Each player must be
     *         registered and distinct. A player may join multiple battles, but
     *         each unordered pair may only appear once in this tournament, even
     *         after settlement. Registration must have reached its nonzero deadline,
     *         or refunds must have ended through resumeAllBattles. Refunded players are ineligible.
     */
    function createBattle(
        address _player0Address,
        address _player1Address
    ) external nonReentrant onlyRole(LIQUIDATOR_ROLE) {
        require(!battleCreationStopped, "Battle creation permanently stopped");
        require(!refundsStarted || battlesResumed, "Refunds active");
        require(
            battlesResumed || (registerDeadline != 0 && block.timestamp >= registerDeadline),
            "Registration deadline not reached"
        );
        require(_player0Address != address(0), "player0 required");
        require(_player1Address != address(0), "player1 required");
        require(_player0Address != _player1Address, "Players must differ");

        require(registeredPlayerAddresses[_player0Address], "player0 not registered");
        require(registeredPlayerAddresses[_player1Address], "player1 not registered");

        bytes32 pairKey = _playerPairKey(_player0Address, _player1Address);
        require(_pairBattleId[pairKey] == 0, "Player pair already exists");

        uint256 battleId = ++_battleCount;
        _pairBattleId[pairKey] = battleId;

        BattleInfo storage b = _battles[battleId];
        b.player0Address = _player0Address;
        b.player1Address = _player1Address;
        b.createdAt = block.timestamp;

        if (!hasParticipatedInBattle[_player0Address]) {
            hasParticipatedInBattle[_player0Address] = true;
            ++participatedPlayerCount;
        }
        if (!hasParticipatedInBattle[_player1Address]) {
            hasParticipatedInBattle[_player1Address] = true;
            ++participatedPlayerCount;
        }

        emit BattleCreated(battleId, msg.sender, _player0Address, _player1Address);
    }

    /**
     * @notice Settle a started battle by declaring its winner.
     * @param _battleId Battle to settle.
     * @param _winner   Winner; must be one of the two seated players.
     */
    function settleBattle(uint256 _battleId, address _winner)
        external
        nonReentrant
        onlyRole(LIQUIDATOR_ROLE)
    {
        BattleInfo storage b = _battles[_battleId];
        require(b.createdAt != 0, "Battle does not exist");
        require(!b.isEnded, "Battle already ended");
        require(
            _winner == b.player0Address || _winner == b.player1Address,
            "Invalid winner address"
        );

        b.winner = _winner;
        b.isEnded = true;

        ++settledBattleCount;

        emit BattleEnded(_battleId, _winner);
    }

    /**
     * @notice End a battle as a draw, based on the liquidator's external ruling.
     * @dev No winner or payout. Draws count toward settledBattleCount.
     *      The player pair remains used and cannot be recreated.
     */
    function closeBattle(uint256 _battleId)
        external
        nonReentrant
        onlyRole(LIQUIDATOR_ROLE)
    {
        BattleInfo storage b = _battles[_battleId];
        require(b.createdAt != 0, "Battle does not exist");
        require(!b.isEnded, "Battle already ended");
        b.winner = address(0);
        b.isEnded = true;
        b.isDraw = true;
        ++settledBattleCount;
        emit BattleClosed(_battleId);
        emit BattleEnded(_battleId, address(0));
    }

    // =====================================================================
    //                          Views
    // =====================================================================

    /**
     * @notice All currently registered addresses, including owner-added players.
     * @dev Successfully refunded players are excluded; failed refunds remain.
     *      Creating or settling a battle does not cancel registration.
     */
    function getRegisteredPlayers() external view returns (address[] memory players) {
        uint256 len = _registrationPlayers.length;
        uint256 count;
        for (uint256 i = 0; i < len; ++i) {
            if (registeredPlayerAddresses[_registrationPlayers[i]]) ++count;
        }
        players = new address[](count);
        uint256 index;
        for (uint256 i = 0; i < len; ++i) {
            address player = _registrationPlayers[i];
            if (registeredPlayerAddresses[player]) players[index++] = player;
        }
    }

    /**
     * @notice Read at most `limit` registration slots, returning active addresses.
     * @dev Continue at nextCursor even if a page is empty. End is reached when
     *      nextCursor == registrationPlayerCount(). Refunded slots are filtered.
     */
    function getRegisteredPlayersPage(uint256 cursor, uint256 limit)
        external view returns (address[] memory players, uint256 nextCursor)
    {
        require(limit > 0 && limit <= MAX_BATCH_SIZE, "Invalid page size");
        uint256 len = _registrationPlayers.length;
        require(cursor <= len, "Invalid cursor");
        nextCursor = cursor + (limit < len - cursor ? limit : len - cursor);
        uint256 count;
        for (uint256 i = cursor; i < nextCursor; ++i) {
            if (registeredPlayerAddresses[_registrationPlayers[i]]) ++count;
        }
        players = new address[](count);
        uint256 index;
        for (uint256 i = cursor; i < nextCursor; ++i) {
            address player = _registrationPlayers[i];
            if (registeredPlayerAddresses[player]) players[index++] = player;
        }
    }

    /// @notice Number of slots to traverse when paging registrations.
    function registrationPlayerCount() external view returns (uint256) {
        return _registrationPlayers.length;
    }

    /// @notice Battle ID for either ordering of a player pair; 0 if never created.
    function getBattleIdByPlayers(address player0, address player1) external view returns (uint256) {
        return _pairBattleId[_playerPairKey(player0, player1)];
    }

    function _playerPairKey(address player0, address player1) internal pure returns (bytes32) {
        return player0 < player1
            ? keccak256(abi.encodePacked(player0, player1))
            : keccak256(abi.encodePacked(player1, player0));
    }

    function getBattleInfo(uint256 _battleId) external view returns (BattleInfo memory) {
        return _battles[_battleId];
    }

    function getBattleCount() external view returns (uint256) {
        return _battleCount;
    }

    // =====================================================================
    //                          Admin
    // =====================================================================

    /**
     * @notice Update the registration fee before the first successful battle creation.
     * @dev Defaults to zero. Existing players retain their actual paidFee for refunds.
     */
    function updateRegistrationFee(uint256 _newFee) external onlyOwner {
        require(_battleCount == 0, "Battle already created");
        registrationFee = _newFee;

        // emit event
        emit RegistrationFeeUpdated(_newFee);
    }

    /**
     * @notice Open or close registration before the first battle is created.
     * @dev The deadline is frozen permanently after the first battle.
     * @param _deadline Unix timestamp in the future to open registration until
     *                  then, or 0 to close registration immediately.
     */
    function setRegisterDeadline(uint256 _deadline) external onlyOwner {
        require(!battleCreationStopped || _deadline == 0, "Battle creation permanently stopped");
        require(!refundsStarted, "Refunds started");
        require(_battleCount == 0, "Battle already created");
        require(_deadline == 0 || _deadline > block.timestamp, "Deadline must be in the future");
        registerDeadline = _deadline;
        emit RegisterDeadlineUpdated(msg.sender, _deadline);
    }

    /// @notice Payment token is withdrawable after creation is stopped and every registered player has a battle seat.
    /// @dev Registration and refunds cannot change the roster after the first
    ///      battle. A nonempty battle list prevents empty-list eligibility.
    function canWithdrawPayment() public view returns (bool) {
        return battleCreationStopped && _battleCount > 0 && participatedPlayerCount == registeredPlayerCount;
    }

    function claimableFee() public view returns (uint256) {
        return canWithdrawPayment() ? PaymentToken.balanceOf(address(this)) : 0;
    }

    /// @notice Withdraw Payment token after permanently stopping creation with all registered players seated.
    /// @dev Battle settlement is not required.
    function claimFee(uint256 _amount) external onlyOwner nonReentrant {
        require(canWithdrawPayment(), "Payment token withdrawal conditions not met");
        require(_amount <= claimableFee(), "Exceeds claimable fees");
        // Transfer Payment token tokens to owner
        PaymentToken.safeTransfer(msg.sender, _amount);
        emit FeeClaimed(msg.sender, _amount);
    }

    /**
     * @notice Recover tokens or native currency to a chosen address.
     * @dev Payment token recovery requires permanently stopped creation and a battle seat for every registered player.
     * @param _token Token address (address(0) = native currency).
     */
    function rescueExtraTokens(address _token, address _to, uint256 _amount)
        external
        onlyOwner
        nonReentrant
    {
        require(_to != address(0), "Invalid address");
        require(_amount > 0, "Amount must be > 0");

        uint256 totalBalance = (_token == address(0))
            ? address(this).balance
            : IERC20(_token).balanceOf(address(this));

        if (_token == address(PaymentToken)) {
            require(canWithdrawPayment(), "Payment token withdrawal conditions not met");
        }
        require(_amount <= totalBalance, "Amount exceeds rescuable balance");

        if (_token == address(0)) {
            (bool ok, ) = _to.call{value: _amount}("");
            require(ok, "ETH transfer failed");
        } else {
            IERC20(_token).safeTransfer(_to, _amount);
        }

        emit ExtraTokensRescued(msg.sender, _token, _to, _amount);
    }
}
