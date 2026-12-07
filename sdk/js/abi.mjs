// sdk/js/abi.mjs — human-readable ABI fragments for SpinBridge / SpinXERC20 / SpinXERC20Lockbox.
// The single source of truth for the JS side (scripts/e2e.mjs and the SDK import from here);
// sdk/vectors.json pins the selectors/topics so the Python SDK (no keccak in stdlib) cannot drift.
export const MESSAGE_TUPLE =
  '(uint256 srcChainId,address srcBridge,uint256 dstChainId,address dstBridge,address srcToken,address dstToken,address sender,address recipient,uint256 amount,uint256 nonce,bytes32 payloadHash)';

export const BRIDGE_ABI = [
  `function send(address token, uint256 amount, uint256 dstChainId, address recipient) returns (bytes32)`,
  `function sendCanonical(address xToken, uint256 amount, uint256 dstChainId, address recipient) returns (bytes32)`,
  `function sendWithPayload(address token, uint256 amount, uint256 dstChainId, address recipient, bytes32 payloadHash) returns (bytes32)`,
  `function sendCanonicalWithPayload(address xToken, uint256 amount, uint256 dstChainId, address recipient, bytes32 payloadHash) returns (bytes32)`,
  `function deliver(${MESSAGE_TUPLE} m, bytes[] sigs)`,
  `function hashMessage(${MESSAGE_TUPLE} m, uint64 epoch) view returns (bytes32)`,
  'function opIdOf(uint256 srcChainId, address srcBridge, uint256 nonce) pure returns (bytes32)',
  'function delivered(bytes32) view returns (bool)',
  'function outboundNonce() view returns (uint256)',
  'function attesterEpoch() view returns (uint64)',
  'function threshold() view returns (uint256)',
  'function attesterCount() view returns (uint256)',
  'function attesters() view returns (address[])',
  'function isAttester(address) view returns (bool)',
  'function paused() view returns (bool)',
  'function DOMAIN_SEPARATOR() view returns (bytes32)',
  'function setAttesters(address[] set, uint256 threshold)',
  'function peers(uint256) view returns (address)',
  'function routes(address,uint256) view returns (address)',
  'function lockboxOf(address) view returns (address)',
  `event Sent(bytes32 indexed opId, uint256 indexed dstChainId, address indexed recipient, ${MESSAGE_TUPLE} message)`,
  'event Delivered(bytes32 indexed opId, uint256 indexed srcChainId, address indexed recipient, address dstToken, uint256 amount)',
  // errors so ethers decodes revert data by name
  'error AlreadyDelivered()', 'error InsufficientSignatures()', 'error TooManySignatures()', 'error InvalidSignature()',
  'error SignersNotAscending()', 'error NotAttester(address signer)', 'error UnknownPeer()', 'error UnknownRoute()',
  'error WrongDestinationChain()', 'error WrongDestinationBridge()', 'error ZeroAmount()', 'error ZeroAddress()',
  'error NoLockbox()', 'error NotGuardian()', 'error SelfPeer()',
  'error LockboxMismatch()', 'error IXERC20_NotHighEnoughLimits()', 'error EnforcedPause()',
];

export const ERC20_ABI = [
  'function balanceOf(address) view returns (uint256)',
  'function approve(address,uint256) returns (bool)',
  'function allowance(address,address) view returns (uint256)',
  'function decimals() view returns (uint8)',
  'function symbol() view returns (string)',
];

export const XERC20_ABI = [
  ...ERC20_ABI,
  'function mintingCurrentLimitOf(address) view returns (uint256)',
  'function burningCurrentLimitOf(address) view returns (uint256)',
  'function mintingMaxLimitOf(address) view returns (uint256)',
  'function burningMaxLimitOf(address) view returns (uint256)',
  'function lockbox() view returns (address)',
];

export const LOCKBOX_ABI = [
  'function withdraw(uint256)',
  'function withdrawTo(address,uint256)',
  'function deposit(uint256)',
  'function depositTo(address,uint256)',
  'function ERC20() view returns (address)',
  'function XERC20() view returns (address)',
];
