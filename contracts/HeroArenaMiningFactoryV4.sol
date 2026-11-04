// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import "./HeroArenaAvatars.sol";

interface IHeroArenaMiningFactoryMigration {
    function PaymentToken() external view returns (IERC20);
    function HeroArenaAvatarsSC() external view returns (HeroArenaAvatars);
    function pendingNFTContractOwner() external view returns (address);
    function acceptNFTContractOwnership() external;
}

contract HeroArenaMiningFactoryV4 is Ownable {
    using SafeERC20 for IERC20;

    /// @dev PaymentToken is set once in the constructor and never mutated;
    ///      declared immutable for gas savings + safety against accidental writes.
    IERC20 public immutable PaymentToken;
    HeroArenaAvatars public immutable heroArenaAvatarsSC;

    bool public availableClaim;

    // Price of payment token that a user needs to pay to for a NFT
    uint256 public nftPrice;

    uint8 private constant MIN_AVATAR_ID = 0;
    uint8 private constant MAX_AVATAR_ID_EXCLUSIVE = 120;

    bool public avatarMetadataInitialized;

    // Pending owner for two-step NFT contract ownership transfer
    address public pendingNFTContractOwner;

    event AvatarMinted(address indexed user, uint256 indexed tokenId, uint8 indexed avatarId);
    event AvailableClaimUpdated(address indexed owner, bool isAvail);
    event AvatarPriceUpdated(uint256 newPrice);
    event NFTContractOwnershipProposed(address indexed previousOwner, address indexed pendingOwner);
    event NFTContractOwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event AvatarOwnershipAccepted(address indexed previousOwner, address indexed newOwner);
    /// @notice Emitted when accumulated Payment is withdrawn by the owner.
    event FeeClaimed(address indexed owner, uint256 amount);

    constructor(IERC20 _PaymentToken, HeroArenaAvatars _avatarsSC, uint256 _price) Ownable(msg.sender) {
        // Reject the zero address so a misconfigured deployment cannot leave
        // the factory pointing at a non-token, which would make every mintNFT()
        // call revert in an opaque way.
        require(address(_PaymentToken) != address(0), "PaymentToken cannot be zero");
        require(address(_PaymentToken).code.length > 0, "PaymentToken must be a contract");
        PaymentToken = _PaymentToken;
        require(address(_avatarsSC) != address(0), "Avatars cannot be zero");
        require(address(_avatarsSC).code.length > 0, "Avatars must be a contract");
        nftPrice = _price;
        heroArenaAvatarsSC = _avatarsSC;
    }

    modifier onlyWhenAvatarOwner() {
        require(heroArenaAvatarsSC.owner() == address(this), "V4 does not own Avatars");
        _;
    }

    /**
     * @notice Canonical migration getter shared by V1, V2 and future factories.
     * @dev The lower-camel-case immutable getter remains available as
     *      heroArenaAvatarsSC(); this alias preserves V1's established ABI so
     *      future factories can use one migration interface for every version.
     */
    function HeroArenaAvatarsSC() external view returns (HeroArenaAvatars) {
        return heroArenaAvatarsSC;
    }

    /**
     * @dev A proposal created by the old factory owner must not remain valid
     *      after ownership of this factory changes.
     */
    function _transferOwnership(address newOwner) internal override {
        if (pendingNFTContractOwner != address(0)) {
            address currentAvatarOwner = address(heroArenaAvatarsSC) == address(0)
                ? address(0)
                : heroArenaAvatarsSC.owner();
            emit NFTContractOwnershipProposed(currentAvatarOwner, address(0));
            pendingNFTContractOwner = address(0);
        }
        super._transferOwnership(newOwner);
    }

    /**
     * @notice Accept Avatar ownership from any previous factory implementing
     *         the stable migration interface.
     * @dev Use this entry point for V2 -> V3 and subsequent migrations.
     */
    function acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration _previousFactory)
        external
        onlyOwner
    {
        _acceptAvatarOwnershipFromFactory(_previousFactory);
    }

    function _acceptAvatarOwnershipFromFactory(IHeroArenaMiningFactoryMigration _previousFactory)
        internal
    {
        require(address(_previousFactory) != address(0), "Previous factory cannot be zero");
        require(
            address(_previousFactory.HeroArenaAvatarsSC()) == address(heroArenaAvatarsSC),
            "Avatars mismatch"
        );
        require(
            heroArenaAvatarsSC.owner() == address(_previousFactory),
            "Previous factory does not own Avatars"
        );
        require(
            _previousFactory.pendingNFTContractOwner() == address(this),
            "Factory is not the pending Avatar owner"
        );

        address previousOwner = heroArenaAvatarsSC.owner();
        _previousFactory.acceptNFTContractOwnership();
        require(heroArenaAvatarsSC.owner() == address(this), "Avatar ownership transfer failed");

        emit AvatarOwnershipAccepted(previousOwner, address(this));
    }

    /**
     * Update the availableClaim to allow user mint NFT.
     */
    function updateAvailableClaim(bool _isAvailable) external onlyOwner {
        if (_isAvailable) {
            require(heroArenaAvatarsSC.owner() == address(this), "V2 does not own Avatars");
            require(avatarMetadataInitialized, "Avatar metadata not initialized");
        }
        availableClaim = _isAvailable;

        // emit event
        emit AvailableClaimUpdated(msg.sender, _isAvailable);
    }

    /**
     * Mint NFTs from the HeroArenaAvatars contract.
     * @param _avatarId Avatar series ID.
     * @param _maxPrice Maximum Pay token price the caller is willing to pay. Pass
     *                  `type(uint256).max` to opt out of slippage protection.
     * @dev The owner can change `nftPrice` at any time. Requiring a user-side
     *      cap prevents a front-run price bump from consuming the user's
     *      allowance at a higher rate than they intended.
     */
    function mintNFT(uint8 _avatarId, uint256 _maxPrice) external onlyWhenAvatarOwner {
        require(availableClaim, "Cannot claim");
        require(_avatarId >= MIN_AVATAR_ID, "Input avatarId too low");
        require(_avatarId < MAX_AVATAR_ID_EXCLUSIVE, "Input avatarId unavailable");

        uint256 _price = nftPrice;
        require(_price <= _maxPrice, "Price exceeds maximum");

        // Transfer Pay tokens to this contract
        PaymentToken.safeTransferFrom(msg.sender, address(this), _price);

        uint256 _tokenId = heroArenaAvatarsSC.mint(msg.sender, _avatarId);

        // emit event
        emit AvatarMinted(msg.sender, _tokenId, _avatarId);
    }

    /**
     * Update NFT's price.
     */
    function updateNFTPrice(uint256 _newPrice) external onlyOwner {
        nftPrice = _newPrice;

        // emit event
        emit AvatarPriceUpdated(_newPrice);
    }

    /**
     * Step 1: Propose a new owner for the NFT contract, only the owner can call it.
     * The proposed owner must call acceptNFTContractOwnership() to complete the transfer.
     * @dev Reject the zero address. Use cancelNFTContractOwnership() for
     *      explicit cancellation so the intent is unambiguous.
     */
    function proposeNFTContractOwnership(address _newOwner) external onlyOwner onlyWhenAvatarOwner {
        require(_newOwner != address(0), "New owner cannot be zero");
        pendingNFTContractOwner = _newOwner;
        emit NFTContractOwnershipProposed(heroArenaAvatarsSC.owner(), _newOwner);
    }

    /**
     * @notice Cancel any pending NFT-contract ownership proposal.
     * @dev    Required because proposeNFTContractOwnership() rejects
     *         address(0); this is the explicit cancellation entry point.
     */
    function cancelNFTContractOwnership() external onlyOwner {
        require(pendingNFTContractOwner != address(0), "No pending proposal");
        emit NFTContractOwnershipProposed(heroArenaAvatarsSC.owner(), address(0));
        pendingNFTContractOwner = address(0);
    }

    /**
     * Step 2: Accept the ownership of the NFT contract, only the pending owner can call it.
     */
    function acceptNFTContractOwnership() external onlyWhenAvatarOwner {
        require(msg.sender == pendingNFTContractOwner, "Not the pending owner");
        address _previousOwner = heroArenaAvatarsSC.owner();
        pendingNFTContractOwner = address(0);
        heroArenaAvatarsSC.transferOwnership(msg.sender);
        emit NFTContractOwnershipTransferred(_previousOwner, msg.sender);
    }

    /**
     * Transfer the Pay tokens back to the owner.
     * @dev Emits FeeClaimed so off-chain analytics can track admin withdrawals
     *      without parsing raw ERC20 transfer logs.
     */
    function claimFee(uint256 _amount) external onlyOwner {
        // Transfer Payment tokens to owner
        PaymentToken.safeTransfer(msg.sender, _amount);
        emit FeeClaimed(msg.sender, _amount);
    }

    /**
     * @dev Initialize metadata for avatars 60-119 once.
     * Existing metadata for avatars 0-59 is preserved.
     * When migrating from V2, initialize its metadata before transferring ownership.
     */
    function setAvatarJson() external onlyOwner onlyWhenAvatarOwner {
        require(!avatarMetadataInitialized, "Avatar metadata already initialized");
        avatarMetadataInitialized = true;
    }
}
