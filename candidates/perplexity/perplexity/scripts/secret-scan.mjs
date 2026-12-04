
const hasDigit = (s) => /\d/.test(s);
const PATTERNS = [
  { type: 'private-key', re: /-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----/g },
  { type: 'aws-access-key', re: /\b(?:AKIA|ASIA)[0-9A-Z]{16}(?![0-9A-Za-z])/g },
  { type: 'github-token', re: /\bgh[pousr]_[A-Za-z0-9]{36,255}(?![A-Za-z0-9])/g },
  { type: 'github-token', re: /\bgithub_pat_[A-Za-z0-9_]{22,255}(?![A-Za-z0-9_])/g },
  { type: 'anthropic-key', re: /\bsk-ant-[A-Za-z0-9_-]{20,}/g },
  { type: 'openai-key', re: /\bsk-(?!ant-)[A-Za-z0-9_-]{20,}/g, valid: hasDigit },
  { type: 'slack-token', re: /\bxox[abprs]-[A-Za-z0-9-]{10,}/g, valid: hasDigit },
  { type: 'google-api-key', re: /\bAIza[0-9A-Za-z_-]{35}(?![0-9A-Za-z_-])/g },
  { type: 'jwt', re: /\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*/g },
];

const ASSIGNMENT = /(?<![A-Za-z0-9_.$-])(["']?)([A-Za-z_][A-Za-z0-9_.-]{0,63})\1\s*(?::|=(?![=>]))\s*(["'`]?)([A-Za-z0-9+/=_.~!@#%^*-]{16,512})(?=$|[\s"'`,;&])/g;
const SECRET_WORDS = new Set([
  'key', 'keys', 'apikey', 'secret', 'secrets', 'secretkey', 'privatekey', 'accesskey',
  'token', 'tokens', 'authtoken', 'accesstoken', 'password', 'passwords', 'passwd', 'pwd',
]);
// A name ending in one of these describes a secret (its path, length, lifetime…) rather than holding one.
const NOT_A_SECRET_SUFFIX = new Set([
  'name', 'names', 'path', 'file', 'filename', 'dir', 'id', 'ids', 'url', 'uri', 'endpoint', 'length', 'len', 'size',
  'type', 'field', 'header', 'env', 'var', 'prefix', 'suffix', 'count', 'ttl', 'expiry', 'expires', 'expiration',
  'limit', 'max', 'min', 'format', 'algorithm', 'alg', 'version', 'hint', 'label', 'policy', 'rotation', 'region',
]);
const PLACEHOLDER = /x{4,}|\*{4,}|\.{3}|example|placeholder|changeme|change_me|your|redacted|dummy|process\.env|environ/i;

function nameWords(name) {
  return name.split(/[^A-Za-z0-9]+|(?<=[a-z0-9])(?=[A-Z])/).filter(Boolean).map((w) => w.toLowerCase());
}

function isSecretName(name) {
  const words = nameWords(name);
  return words.some((w) => SECRET_WORDS.has(w)) && !NOT_A_SECRET_SUFFIX.has(words.at(-1));
}

// Shannon entropy in bits per character.
function entropy(s) {
  const counts = new Map();
  for (const ch of s) counts.set(ch, (counts.get(ch) ?? 0) + 1);
  let bits = 0;
  for (const n of counts.values()) bits -= (n / s.length) * Math.log2(n / s.length);
  return bits;
}

function looksRandom(value) {
  return /[A-Za-z]/.test(value) && /\d/.test(value) && !PLACEHOLDER.test(value)
    && new Set(value).size >= 8 && entropy(value) >= 3;
}

export function findSecrets(text) {
  if (typeof text !== 'string' || text === '') return [];
  const findings = [];
  text.split(/\r?\n/).forEach((lineText, index) => {
    const line = index + 1;
    const types = new Set();
    const spans = [];
    for (const { type, re, valid } of PATTERNS) {
      for (const m of lineText.matchAll(re)) {
        if (valid && !valid(m[0])) continue;
        types.add(type);
        spans.push([m.index, m.index + m[0].length]);
      }
    }
    for (const m of lineText.matchAll(ASSIGNMENT)) {
      const [whole, , name, , value] = m;
      const start = m.index + whole.length - value.length;
      const overlapsKnown = spans.some(([a, b]) => start < b && a < start + value.length);
      if (!overlapsKnown && isSecretName(name) && looksRandom(value)) types.add('secret-assignment');
    }
    for (const type of types) findings.push({ type, line });
  });
  return findings;
}

// --------------------------------------------------------------- paths

const SENSITIVE_NAME = [
  /^\.env/, // .env, .env.local, .envrc … (examples and samples are excluded below)
  /\.(?:pem|key|p12|pfx)$/,
  /^id_(?:rsa|dsa|ecdsa|ed25519)(?:_sk)?$/,
  /^\.(?:npmrc|netrc|pypirc|git-credentials)$/,
  /^_netrc$/,
  /^credentials/,
  /storage-state.*\.json$/,
];
const EXAMPLE_NAME = /\.(?:example|sample)$/;

export function isSensitivePath(path) {
  if (typeof path !== 'string') return false;
  const name = path.split(/[\\/]/).filter(Boolean).at(-1)?.toLowerCase() ?? '';
  if (name === '' || EXAMPLE_NAME.test(name)) return false;
  return SENSITIVE_NAME.some((re) => re.test(name));
}
