// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.29;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import "./HeroArenaBattleFields.sol";

contract HeroArenaMiningBattleFieldV2 is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    IERC20 public PaymentToken;
    HeroArenaBattleFields public immutable heroArenaBattleFieldsSC;

    bool public availableClaim;
    bool public battleFieldsInitialized;

    // Price of Payment token that a user needs to pay to for a NFT
    uint256 public nftPrice;

    uint8 private constant MIN_BATTLEFIELD_ID = 2;
    uint8 private constant MAX_BATTLEFIELD_ID_EXCLUSIVE = 10;

    // Pending owner for two-step NFT contract ownership transfer
    address public pendingNFTContractOwner;

    event BattleFieldMinted(address indexed user, uint256 indexed tokenId, uint8 indexed battleFieldId);
    event AvailableClaimUpdated(address indexed owner, bool isAvail);
    event BattleFieldPriceUpdated(uint256 newPrice);
    event BattleFieldsInitialized(address indexed battleFieldsContract);
    event NFTContractOwnershipProposed(address indexed previousOwner, address indexed pendingOwner);
    event NFTContractOwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    constructor(IERC20 _PaymentToken, HeroArenaBattleFields _battleFieldsSC, uint256 _price) Ownable(msg.sender) {
        require(address(_PaymentToken) != address(0), "PaymentToken cannot be zero");
        require(address(_PaymentToken).code.length > 0, "PaymentToken must be a contract");
        PaymentToken = _PaymentToken;
        require(address(_battleFieldsSC) != address(0), "BattleFields cannot be zero");
        require(address(_battleFieldsSC).code.length > 0, "BattleFields must be a contract");
        nftPrice = _price;
        heroArenaBattleFieldsSC = _battleFieldsSC;
    }

    /**
     * Initialize V2 after the existing BattleFields contract ownership
     * has been transferred to this contract. This can only be performed once.
     */
    function initializeBattleFields() external onlyOwner {
        require(!battleFieldsInitialized, "BattleFields already initialized");
        require(heroArenaBattleFieldsSC.owner() == address(this), "V2 is not BattleFields owner");

        battleFieldsInitialized = true;

        emit BattleFieldsInitialized(address(heroArenaBattleFieldsSC));
    }

    /**
     * Update the availableClaim to allow user mint NFT.
     */
    function updateAvailableClaim(bool _isAvailable) external onlyOwner {
        availableClaim = _isAvailable;

        // emit event
        emit AvailableClaimUpdated(msg.sender, _isAvailable);
    }

    /**
     * Mint NFTs from the HeroArenaBattleFields contract.
     */
    function mintNFT(uint8 _battleFieldId) external nonReentrant {
        require(availableClaim, "Cannot claim");
        require(battleFieldsInitialized, "BattleFields not initialized");
        require(_battleFieldId >= MIN_BATTLEFIELD_ID, "Input battleFieldId too low");
        require(_battleFieldId < MAX_BATTLEFIELD_ID_EXCLUSIVE, "Input battleFieldId unavailable");
        require(!_hasBattleField(msg.sender, _battleFieldId), "BattleField already owned");

        // Transfer Payment tokens to this contract
        uint256 price = nftPrice;
        uint256 balanceBefore = PaymentToken.balanceOf(address(this));
        PaymentToken.safeTransferFrom(msg.sender, address(this), price);
        require(PaymentToken.balanceOf(address(this)) == balanceBefore + price, "Incorrect payment received");

        uint256 _tokenId = heroArenaBattleFieldsSC.mint(msg.sender, _battleFieldId);

        // emit event
        emit BattleFieldMinted(msg.sender, _tokenId, _battleFieldId);
    }

    /**
     * @dev Use only query methods exposed by the already-deployed BattleFields
     * contract. The mainnet deployment predates hasBattleField(address,uint8),
     * so calling that newer helper would make every V2 purchase revert.
     */
    function _hasBattleField(address _owner, uint8 _battleFieldId) internal view returns (bool) {
        uint256[] memory tokenIds = heroArenaBattleFieldsSC.getTokensByOwner(_owner);
        uint8[] memory battleFieldIds = heroArenaBattleFieldsSC.getBattleFieldIdBatch(tokenIds);

        for (uint256 i = 0; i < battleFieldIds.length; i++) {
            if (battleFieldIds[i] == _battleFieldId) {
                return true;
            }
        }
        return false;
    }

    /**
     * Update NFT's price.
     */
    function updateNFTPrice(uint256 _newPrice) external onlyOwner {
        nftPrice = _newPrice;

        // emit event
        emit BattleFieldPriceUpdated(_newPrice);
    }

    /**
     * Step 1: Propose a new owner for the NFT contract, only the owner can call it.
     * The proposed owner must call acceptNFTContractOwnership() to complete the transfer.
     * Call with address(0) to cancel a pending proposal.
     */
    function proposeNFTContractOwnership(address _newOwner) external onlyOwner {
        pendingNFTContractOwner = _newOwner;
        emit NFTContractOwnershipProposed(heroArenaBattleFieldsSC.owner(), _newOwner);
    }

    /**
     * Step 2: Accept the ownership of the NFT contract, only the pending owner can call it.
     */
    function acceptNFTContractOwnership() external {
        require(msg.sender == pendingNFTContractOwner, "Not the pending owner");
        address _previousOwner = heroArenaBattleFieldsSC.owner();
        pendingNFTContractOwner = address(0);
        heroArenaBattleFieldsSC.transferOwnership(msg.sender);
        emit NFTContractOwnershipTransferred(_previousOwner, msg.sender);
    }

    /**
     * Transfer the Payment tokens back to the owner.
     */
    function claimFee(uint256 _amount) external onlyOwner {
        // Transfer Payment tokens to owner
        PaymentToken.safeTransfer(msg.sender, _amount);
    }
}   
