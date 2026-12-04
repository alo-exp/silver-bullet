import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { extractVerdict as parseVerdict } from './verdict-parse.mjs';

const ASK_SCRIPT = path.join(path.dirname(fileURLToPath(import.meta.url)), 'ask.mjs');

export const DEFAULT_BASE_URL = 'https://www.perplexity.ai/';
export const DEFAULT_TIMEOUT_MIN = 25;
export const MIN_ANSWER_CHARS = 40;
export const COMPOSER_PREFIX_CHARS = 200;
export const COMPOSER_MIN_RATIO = 0.9;
export const PASTE_CHUNK_CHARS = 30000;

export const USAGE = [
  'usage:',
  '  node ask.mjs list',
  '  node ask.mjs login [--out <path>]',
  '  node ask.mjs ask "<Model>" <promptFile> <outFile> [--thread <url>] [--attach <file>]... [--no-thinking] [--timeout-min N] [--allow-sensitive]',
  '  node ask.mjs capture <threadUrl> <outFile> [--wait-min N]',
].join('\n');

export const DEFAULT_CAPTURE_WAIT_MIN = 2;
export const DEFAULT_START_TIMEOUT_MS = 300_000;

export const DEFAULT_UI_TIMEOUT_MS = 15_000;
export const DEFAULT_LOGIN_TIMEOUT_MS = 600_000;
export const DEFAULT_LOGIN_GRACE_MS = 3_000;

function positiveMs(raw, fallback) {
  const ms = Number(raw);
  return nonEmpty(raw) && Number.isFinite(ms) && ms > 0 ? ms : fallback;
}

export function resolveStartTimeoutMs(env = process.env) {
  return positiveMs(env.PERPLEXITY_START_TIMEOUT_MS, DEFAULT_START_TIMEOUT_MS);
}
export function resolveUiTimeoutMs(env = process.env) {
  return positiveMs(env.PERPLEXITY_UI_TIMEOUT_MS, DEFAULT_UI_TIMEOUT_MS);
}
export function resolveLoginTimeoutMs(env = process.env) {
  return positiveMs(env.PERPLEXITY_LOGIN_TIMEOUT_MS, DEFAULT_LOGIN_TIMEOUT_MS);
}
export function resolveLoginGraceMs(env = process.env) {
  return positiveMs(env.PERPLEXITY_LOGIN_GRACE_MS, DEFAULT_LOGIN_GRACE_MS);
}


export function browserDirs(env = process.env, platform = process.platform, home = os.homedir()) {
  const cache = platform === 'darwin' ? path.join(home, 'Library', 'Caches', 'ms-playwright') : path.join(home, '.cache', 'ms-playwright');
  return [env.PLAYWRIGHT_BROWSERS_PATH, cache, '/opt/pw-browsers'].filter(Boolean);
}

const CHROMIUM_BINARIES = new Set(['chrome', 'headless_shell', 'chrome-headless-shell', 'Google Chrome for Testing', 'Chromium']);

function statOf(file) {
  try {
    return fs.statSync(file, { throwIfNoEntry: false });
  } catch {
    return undefined;
  }
}
const writableByOthers = (stat) => (stat.mode & 0o022) !== 0;
const safeDir = (folder) => {
  const stat = statOf(folder);
  return Boolean(stat?.isDirectory()) && !writableByOthers(stat);
};
function isExecutableFile(file) {
  const stat = statOf(file);
  if (!stat?.isFile()) return false;
  try {
    fs.accessSync(file, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

export function findChromium(dir, { headed = false } = {}) {
  if (!safeDir(dir)) return null;
  let builds;
  try {
    builds = fs.readdirSync(dir)
      .map((name) => {
        const match = /^chromium(_headless_shell)?-(\d+)$/.exec(name);
        return { name, shell: Boolean(match?.[1]), build: Number(match?.[2]) };
      })
      .filter((b) => b.build && !(headed && b.shell))
      .sort((a, b) => b.build - a.build);
  } catch {
    return null;
  }
  const search = (folder, depth) => {
    if (!safeDir(folder)) return null;
    let entries;
    try {
      entries = fs.readdirSync(folder, { withFileTypes: true });
    } catch {
      return null;
    }
    for (const entry of entries) {
      if (!CHROMIUM_BINARIES.has(entry.name)) continue;
      const full = path.join(folder, entry.name);
      const stat = statOf(full);
      if (stat?.isFile() && !writableByOthers(stat) && isExecutableFile(full)) return full;
    }
    if (depth === 0) return null;
    for (const entry of entries) {
      const full = path.join(folder, entry.name);
      if (statOf(full)?.isDirectory()) {
        const found = search(full, depth - 1);
        if (found) return found;
      }
    }
    return null;
  };
  for (const { name } of builds) {
    const found = search(path.join(dir, name), 5);
    if (found) return found;
  }
  return null;
}

export function chromiumFallback({ dirs = browserDirs(), env = process.env, headed = false } = {}) {
  for (const dir of dirs) {
    const found = findChromium(dir, { headed });
    if (found) return found;
  }
  return nonEmpty(env.CHROME_PATH) && isExecutableFile(env.CHROME_PATH) ? env.CHROME_PATH : null;
}

export class UsageError extends Error {
  constructor(message) {
    super(message);
    this.name = 'UsageError';
    this.exitCode = 2;
  }
}

const present = (value) => value !== undefined && value !== null;
const nonEmpty = (value) => present(value) && String(value).trim() !== '';


export function resolveBaseUrl(env = process.env) {
  const raw = env.PERPLEXITY_BASE_URL;
  if (!nonEmpty(raw)) return DEFAULT_BASE_URL;
  let url;
  try {
    url = new URL(raw);
  } catch {
    throw new Error(`PERPLEXITY_BASE_URL is not a valid URL: ${raw}`);
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') {
    throw new Error(`PERPLEXITY_BASE_URL must use http or https: ${raw}`);
  }
  if (url.protocol === 'http:' && !isLoopbackHost(url.hostname)) {
    throw new Error(`PERPLEXITY_BASE_URL must use https; plain http is allowed only for a loopback host: ${raw}`);
  }
  return url.href;
}

export function isLoopbackHost(hostname) {
  return /^(?:localhost|.+\.localhost|127(?:\.\d{1,3}){3}|\[::1\])$/i.test(String(hostname ?? ''));
}

export function originOf(url) {
  return new URL(url).origin;
}


export function defaultStoragePath(homedir = os.homedir()) {
  return path.join(homedir, '.config', 'perplexity-skill', 'storage-state.json');
}

export function sharedStoragePath(homedir = os.homedir()) {
  return path.join(homedir, '.config', 'browser-sessions', 'storage-state.json');
}

export const REFRESH_HINT =
  'Locally, run /browser-login-refresh perplexity; in the cloud, ask the user to refresh the BROWSER_STORAGE_STATE ' +
  'variable. Never ask for or paste cookies in chat.';

const stripBom = (text) => String(text).replace(/^\uFEFF/, '');

function parseStorageJson(text, label) {
  let value;
  try {
    value = JSON.parse(stripBom(text));
  } catch {
    throw new Error(`${label} is not valid JSON`);
  }
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error(`${label} must contain a JSON object (a Playwright storageState)`);
  }
  return value;
}

function readStorageJson(file, label) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (err) {
    throw new Error(`cannot read ${label} ${file}: ${err.code ?? 'read error'}`);
  }
  return parseStorageJson(decodeIfBase64(text), `${label} (${file})`);
}

function decodeIfBase64(text) {
  const trimmed = stripBom(text).trim();
  if (trimmed.startsWith('{')) return trimmed;
  const compact = trimmed.replace(/\s+/g, '');
  if (!/^[A-Za-z0-9+/=_-]+$/.test(compact)) return trimmed;
  return stripBom(Buffer.from(compact, 'base64').toString('utf8'));
}

function decodeEnvBase64(value, name) {
  const trimmed = stripBom(value).trim();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    throw new Error(
      `${name} holds raw JSON, but it must be the base64 of a storageState file (for example the output of ` +
        `\`base64 < storage-state.json\`). ${REFRESH_HINT}`,
    );
  }
  const text = Buffer.from(trimmed.replace(/\s+/g, ''), 'base64').toString('utf8');
  return parseStorageJson(text, `${name} (decoded from base64)`);
}

function loadStorageState(env, homedir) {
  for (const [variable, source] of [['PERPLEXITY_STORAGE_STATE_FILE', 'env-file'], ['BROWSER_STORAGE_STATE_FILE', 'browser-env-file']]) {
    const file = env[variable];
    if (!nonEmpty(file)) continue;
    if (!fs.existsSync(file)) throw new Error(`${variable} points to a file that does not exist: ${file}. ${REFRESH_HINT}`);
    return { source, path: file, storageState: readStorageJson(file, variable) };
  }
  for (const [variable, source] of [['BROWSER_STORAGE_STATE', 'browser-env-base64'], ['PERPLEXITY_STORAGE_STATE', 'env-base64']]) {
    if (nonEmpty(env[variable])) return { source, storageState: decodeEnvBase64(env[variable], variable) };
  }
  for (const [file, source, label] of [
    [sharedStoragePath(homedir), 'shared-file', 'shared session file'],
    [defaultStoragePath(homedir), 'default-file', 'legacy session file'],
  ]) {
    if (fs.existsSync(file)) return { source, path: file, storageState: readStorageJson(file, label) };
  }
  throw new Error(
    'No Perplexity session found (looked for PERPLEXITY_STORAGE_STATE_FILE, BROWSER_STORAGE_STATE_FILE, ' +
      `BROWSER_STORAGE_STATE, PERPLEXITY_STORAGE_STATE, ${sharedStoragePath(homedir)} and ${defaultStoragePath(homedir)}). ` +
      REFRESH_HINT,
  );
}

export function resolveStorageState({ env = process.env, homedir = os.homedir(), baseUrl } = {}) {
  const loaded = loadStorageState(env, homedir);
  return { ...loaded, storageState: scopeStorageState(loaded.storageState, baseUrl ?? resolveBaseUrl(env)) };
}

export function siteHost(baseUrl) {
  return new URL(baseUrl).hostname.toLowerCase().replace(/^www\./, '');
}

function onSite(host, site) {
  const h = String(host ?? '').toLowerCase().replace(/^\./, '');
  return h !== '' && (h === site || h.endsWith('.' + site));
}

function hostOf(url) {
  try {
    return new URL(url).hostname;
  } catch {
    return '';
  }
}

export function isOnSite(url, baseUrl) {
  return onSite(hostOf(url), siteHost(baseUrl));
}

export function scopeStorageState(state, baseUrl) {
  const site = siteHost(baseUrl);
  return {
    ...state,
    cookies: (state.cookies ?? []).filter((c) => onSite(c.domain ?? hostOf(c.url), site)),
    origins: (state.origins ?? []).filter((o) => onSite(hostOf(o.origin), site)),
  };
}

export function browserEnv(env = process.env) {
  return Object.fromEntries(Object.entries(env).filter(([key]) => !/STORAGE_STATE/i.test(key)));
}

export function shellQuote(value) {
  const text = String(value ?? '');
  return /^[A-Za-z0-9_\/.,:=@%+-]+$/.test(text) ? text : `'${text.replace(/'/g, `'\\''`)}'`;
}

// The command that fetches a submitted prompt's answer later, ready to paste into a shell.
export function captureCommand(thread, outFile, script = ASK_SCRIPT) {
  return `node ${shellQuote(script)} capture ${shellQuote(thread)} ${shellQuote(outFile)}`;
}

// -------------------------------------------------------------- CLI args

function takeValue(tokens, index, flag) {
  const value = tokens[index + 1];
  if (value === undefined || value === '' || value.startsWith('--')) {
    throw new UsageError(`${flag} requires a value`);
  }
  return value;
}

// The live site first shows a new thread at /search/new/<uuid>, which loads the home page if opened later.
export function isTransientThreadPath(pathname) {
  return /^\/search\/new(\/|$)/.test(pathname);
}

// A thread URL must be on the base URL's origin (so plain http only on a loopback base) with a /search/<id> path, so
// the session's cookies are never sent anywhere else.
function parseThreadUrl(value, flag, baseUrl) {
  let url;
  try {
    url = new URL(value);
  } catch {
    throw new UsageError(`${flag} must be an absolute URL: ${value}`);
  }
  const base = new URL(baseUrl);
  if (url.origin !== base.origin) {
    throw new UsageError(`${flag} must be a thread on ${base.origin}: ${value}`);
  }
  if (url.protocol === 'http:' && !isLoopbackHost(url.hostname)) {
    throw new UsageError(`${flag} must use https: ${value}`);
  }
  if (!/^\/search\/[^/]+/.test(url.pathname)) {
    throw new UsageError(`${flag} must be a thread URL with a /search/<id> path: ${value}`);
  }
  if (isTransientThreadPath(url.pathname)) {
    throw new UsageError(
      `${flag} is a temporary /search/new/ URL, which opens the home page, not the thread: ${value}. Use the thread's ` +
        'settled URL (the last `thread:` line, the meta file, or the thread in the sidebar\'s Recents)',
    );
  }
  return value;
}

function parsePositiveMinutes(value, flag) {
  const n = Number(value);
  if (!/^\d+(\.\d+)?$/.test(value) || !(n > 0)) {
    throw new UsageError(`${flag} must be a positive number of minutes: ${value}`);
  }
  return n;
}

function parseLogin(rest) {
  let out = null;
  for (let i = 0; i < rest.length; i++) {
    const token = rest[i];
    if (token === '--out') {
      if (out !== null) throw new UsageError('--out given more than once');
      out = takeValue(rest, i, '--out');
      i++;
    } else if (token.startsWith('-')) {
      throw new UsageError(`unknown option: ${token}`);
    } else {
      throw new UsageError(`unexpected argument: ${token}`);
    }
  }
  return { command: 'login', out };
}

function parseAsk(rest, baseUrl) {
  const positionals = [];
  const opts = { thread: null, attachments: [], thinking: true, timeoutMin: DEFAULT_TIMEOUT_MIN, allowSensitive: false };
  let threadSeen = false;
  let timeoutSeen = false;
  for (let i = 0; i < rest.length; i++) {
    const token = rest[i];
    switch (token) {
      case '--thread':
        if (threadSeen) throw new UsageError('--thread given more than once');
        threadSeen = true;
        opts.thread = parseThreadUrl(takeValue(rest, i, '--thread'), '--thread', baseUrl());
        i++;
        break;
      case '--attach':
        opts.attachments.push(takeValue(rest, i, '--attach'));
        i++;
        break;
      case '--no-thinking':
        opts.thinking = false;
        break;
      case '--allow-sensitive':
        opts.allowSensitive = true;
        break;
      case '--timeout-min':
        if (timeoutSeen) throw new UsageError('--timeout-min given more than once');
        timeoutSeen = true;
        opts.timeoutMin = parsePositiveMinutes(takeValue(rest, i, '--timeout-min'), '--timeout-min');
        i++;
        break;
      default:
        if (token.startsWith('-')) throw new UsageError(`unknown option: ${token}`);
        positionals.push(token);
    }
  }
  if (positionals.length < 3) {
    throw new UsageError(`ask needs <Model> <promptFile> <outFile>; got ${positionals.length} positional argument(s)`);
  }
  if (positionals.length > 3) throw new UsageError(`unexpected argument: ${positionals[3]}`);
  const [model, promptFile, outFile] = positionals;
  if (model.trim() === '') throw new UsageError('the model label is empty');
  return { command: 'ask', model, promptFile, outFile, ...opts };
}

function parseCapture(rest, baseUrl) {
  const positionals = [];
  let waitMin = DEFAULT_CAPTURE_WAIT_MIN;
  let waitSeen = false;
  for (let i = 0; i < rest.length; i++) {
    const token = rest[i];
    if (token === '--wait-min') {
      if (waitSeen) throw new UsageError('--wait-min given more than once');
      waitSeen = true;
      waitMin = parsePositiveMinutes(takeValue(rest, i, '--wait-min'), '--wait-min');
      i++;
    } else if (token.startsWith('-')) {
      throw new UsageError(`unknown option: ${token}`);
    } else {
      positionals.push(token);
    }
  }
  if (positionals.length !== 2) throw new UsageError('capture needs <threadUrl> <outFile>');
  return { command: 'capture', thread: parseThreadUrl(positionals[0], '<threadUrl>', baseUrl()), outFile: positionals[1], waitMin };
}

export function parseArgs(argv, { baseUrl } = {}) {
  const base = () => baseUrl ?? resolveBaseUrl();
  const [command, ...rest] = argv;
  if (command === undefined) throw new UsageError('missing command');
  if (command === 'list') {
    if (rest.length > 0) throw new UsageError('list takes no arguments');
    return { command: 'list' };
  }
  if (command === 'login') return parseLogin(rest);
  if (command === 'ask') return parseAsk(rest, base);
  if (command === 'capture') return parseCapture(rest, base);
  throw new UsageError(`unknown command: ${command}`);
}


export function isRefusedModel(label) {
  const text = String(label ?? '').trim();
  return /nemotron/i.test(text) || text.toLowerCase() === 'best';
}

export function menuItemLabel(text) {
  return normaliseWhitespace(String(text ?? '').split(/\r?\n/).find((line) => line.trim() !== '') ?? '');
}

export function matchModelItems(itemTexts, model) {
  const want = normaliseWhitespace(model);
  return itemTexts.flatMap((text, i) => (want !== '' && menuItemLabel(text) === want ? [i] : []));
}


export function normaliseWhitespace(text) {
  return String(text ?? '').replace(/\s+/g, ' ').trim();
}

export function composerMatches(readBack, prompt) {
  const want = normaliseWhitespace(prompt);
  const got = normaliseWhitespace(readBack);
  if (want.length === 0 || got.length === 0) return false;
  const prefix = want.slice(0, COMPOSER_PREFIX_CHARS);
  return got.includes(prefix) && got.length >= COMPOSER_MIN_RATIO * want.length;
}


export { extractVerdict } from './verdict-parse.mjs';


export function isSelected({ ariaChecked, ariaPressed, dataState } = {}) {
  if (present(ariaChecked)) return ariaChecked === 'true';
  if (present(ariaPressed)) return ariaPressed === 'true';
  if (present(dataState)) return ['checked', 'on', 'active', 'selected'].includes(dataState);
  return false;
}

export function hasSelectionState({ ariaChecked, ariaPressed, dataState } = {}) {
  return present(ariaChecked) || present(ariaPressed) || present(dataState);
}

export const DEFAULT_UNMARKED_SETTLE_MS = 60_000;
export function completionStep(prev, { text, busy, finished = true, now = Date.now() }, { unmarkedSettleMs = DEFAULT_UNMARKED_SETTLE_MS } = {}) {
  const body = String(text ?? '');
  const same = body.length > 0 && !busy && prev.last === body;
  const stable = same ? prev.stable + 1 : 0;
  const since = same ? prev.since ?? now : now;
  const done = stable >= 2 && (finished || now - since >= unmarkedSettleMs);
  return { last: body, stable, since, done };
}

export const STOP_LABEL = /^\s*stop( generating| response| answering)?\s*$/i;
export function isStopLabel(name) {
  return STOP_LABEL.test(String(name ?? ''));
}

export function resolveUnmarkedSettleMs(env = process.env) {
  const raw = env.PERPLEXITY_UNMARKED_SETTLE_MS;
  const ms = Number(raw);
  return raw && Number.isFinite(ms) && ms >= 0 ? ms : DEFAULT_UNMARKED_SETTLE_MS;
}

export function isEmptyAnswer(text) {
  if (parseVerdict(String(text ?? '')) !== null) return false;
  return String(text ?? '').trim().length < MIN_ANSWER_CHARS;
}

export const MAX_MALFORMED_CHARS = 1000;
export function isMalformedAnswer(text) {
  const t = String(text ?? '').trim();
  if (t === '' || t.length >= MAX_MALFORMED_CHARS) return false;
  const body = t.replace(/^```[\w-]*[ \t]*\n?/, '').replace(/\n?```\s*$/, '').trim();
  if (/^[{[]/.test(body)) {
    try {
      const value = JSON.parse(body);
      return value !== null && typeof value === 'object';
    } catch {
      return false;
    }
  }
  return /^[a-z][a-z0-9]*(?:_[a-z0-9]+)+\s*\([\s\S]*\)\s*;?$/i.test(body);
}

export const LOGIN_LABEL = /^\s*(sign in|log in)\s*$/i;
export function isLoginLabel(name) {
  return LOGIN_LABEL.test(String(name ?? ''));
}

export function headedFor(command, env = process.env) {
  if (command === 'login') return env.PERPLEXITY_HEADLESS !== '1';
  return env.PERPLEXITY_HEADED === '1';
}

export const DEFAULT_POLL_MS = 10000;
export function resolvePollMs(env = process.env) {
  const ms = Number(env.PERPLEXITY_POLL_MS);
  return Number.isFinite(ms) && ms > 0 ? ms : DEFAULT_POLL_MS;
}

export function hasAuthCookie(cookies) {
  return (cookies ?? []).some((c) => /session-token/i.test(c.name) && Boolean(c.value));
}


const CHIP_ELLIPSIS = /^(.*?)(?:\.\.\.|…)(.*)$/;
const MIN_CHIP_PREFIX_CHARS = 3;

export function chipMatchesFile(chipText, basename) {
  const chip = normaliseWhitespace(chipText);
  const name = normaliseWhitespace(basename);
  if (chip === '' || name === '') return false;
  if (chip === name) return true;
  const match = CHIP_ELLIPSIS.exec(chip);
  if (!match) return false;
  const prefix = match[1].trim();
  const suffix = match[2].trim();
  return prefix.length >= MIN_CHIP_PREFIX_CHARS && suffix !== '' && name.startsWith(prefix) && name.endsWith(suffix);
}

export function chipsCoverFiles(chipTexts, basenames) {
  const holder = new Array(chipTexts.length).fill(-1); // chip index -> index of the file it is given to
  const give = (file, tried) => {
    for (let chip = 0; chip < chipTexts.length; chip++) {
      if (tried[chip] || !chipMatchesFile(chipTexts[chip], basenames[file])) continue;
      tried[chip] = true;
      if (holder[chip] === -1 || give(holder[chip], tried)) {
        holder[chip] = file;
        return true;
      }
    }
    return false;
  };
  return basenames.every((_, file) => give(file, new Array(chipTexts.length).fill(false)));
}

const isHighSurrogate = (code) => code >= 0xd800 && code <= 0xdbff;
const isLowSurrogate = (code) => code >= 0xdc00 && code <= 0xdfff;

function cutLongLine(line, limit) {
  const pieces = [];
  let start = 0;
  while (line.length - start > limit) {
    let end = start + limit;
    if (isLowSurrogate(line.charCodeAt(end)) && isHighSurrogate(line.charCodeAt(end - 1))) end -= 1;
    pieces.push(line.slice(start, end));
    start = end;
  }
  pieces.push(line.slice(start));
  return pieces;
}

export function splitPromptChunks(text, limit = PASTE_CHUNK_CHARS) {
  if (!Number.isInteger(limit) || limit < 2) {
    throw new RangeError(`chunk limit must be an integer of at least 2: ${limit}`);
  }
  const source = String(text ?? '');
  if (source === '') return [];
  const lines = source.match(/[^\n]*\n|[^\n]+/g);
  const chunks = [];
  let current = '';
  for (const line of lines) {
    if (line.length > limit) {
      if (current !== '') chunks.push(current);
      const pieces = cutLongLine(line, limit);
      chunks.push(...pieces.slice(0, -1));
      current = pieces[pieces.length - 1];
      continue;
    }
    if (current.length + line.length > limit) {
      chunks.push(current);
      current = '';
    }
    current += line;
  }
  if (current !== '') chunks.push(current);
  return chunks;
}

export function resolvePasteChunkChars(env = process.env) {
  const n = Number(env.PERPLEXITY_PASTE_CHUNK);
  return Number.isInteger(n) && n >= 2 ? n : PASTE_CHUNK_CHARS;
}


export const MAX_QUERY_CHARS = 40_000;

export function resolveMaxQueryChars(env = process.env) {
  const raw = String(env.PERPLEXITY_MAX_QUERY_CHARS ?? '').trim();
  const n = Number(raw);
  return /^\d+$/.test(raw) && n > 0 ? n : MAX_QUERY_CHARS;
}

export function queryLengthProblem(chars, limit) {
  if (chars <= limit) return null;
  return (
    `prompt is ${chars} characters; Perplexity accepts at most ${limit} per query. ` +
    'Move the artifact into an attachment (--attach) or condense the ledger.'
  );
}

export function queryWarnChars(limit) {
  return Math.floor(limit * 0.9);
}

export function limitBannerText(pageText) {
  const line = String(pageText ?? '')
    .split('\n')
    .map((text) => text.trim())
    .find((text) => /characters over the limit/i.test(text));
  return line ?? null;
}


export const COPY_PREFIX_CHARS = 200;
export const COPY_LENGTH_TOLERANCE_PERCENT = 15;

export function comparableText(text) {
  return normaliseWhitespace(
    String(text ?? '')
      .replace(/\[((?:[^[\]]|\[[^[\]]*\])*)\]\((?:[^()]|\([^()]*\))*\)/g, '$1')
      .replace(/^[ \t]*(?:[-*+]|\d+[.)])[ \t]+/gm, '')
      .replace(/[#*_>`[\]]/g, ''),
  );
}

// Citation chips are not prose. In the markdown a chip is a link whose label is one domain-like word, such as
// [en.wikipedia](https://en.wikipedia.org/wiki/Water), optionally followed by a +N count. The chip's own whitespace goes too.
const CITATION_LINK = /[ \t]*\[[a-z0-9.-]+\]\((?:[^()]|\([^()]*\))*\)(?:[ \t]*\+\d+)?/gi;
// On the page a chip is its own line: the domain-like label, or a +N count line.
const CHIP_LINE = /^(?:[a-z0-9.-]+|\+\d+)$/i;

function withoutCitations(markdown) {
  return String(markdown ?? '').replace(CITATION_LINK, '');
}

function withoutChipLines(text) {
  return String(text ?? '')
    .split(/\r?\n/)
    .filter((line) => !CHIP_LINE.test(line.trim()))
    .join('\n');
}

// True when the markdown copy of an answer agrees with the page's text of it: the first and last 200 comparable
// characters, the length within 15%, and the verdict line (the same verdict, or none in both). Anything else (the
// prompt, text another run left on the clipboard, an empty clipboard, a copy whose verdict sits in a code fence) fails,
// and the caller keeps the page's text.
export function markdownMatchesAnswer(markdown, answer) {
  const plain = comparableText(withoutChipLines(answer));
  const copy = comparableText(withoutCitations(markdown));
  if (plain === '' || copy === '') return false;
  const drift = Math.abs(copy.length - plain.length);
  return (
    copy.includes(plain.slice(0, COPY_PREFIX_CHARS)) &&
    copy.includes(plain.slice(-COPY_PREFIX_CHARS)) &&
    drift * 100 <= COPY_LENGTH_TOLERANCE_PERCENT * plain.length &&
    parseVerdict(withoutCitations(markdown)) === parseVerdict(withoutChipLines(answer))
  );
}

// Raw HTML the markdown copy must not carry. Generic words in angle brackets (Array<string>) are not tags.
const HTML_TAG_NAMES =
  'a|abbr|address|area|article|aside|audio|b|base|bdi|bdo|blockquote|body|br|button|canvas|caption|center|cite|code|' +
  'col|colgroup|data|dd|del|details|dfn|dialog|div|dl|dt|em|embed|fieldset|figcaption|figure|font|footer|form|frame|' +
  'frameset|h[1-6]|head|header|hr|html|i|iframe|img|input|ins|kbd|label|legend|li|link|main|map|mark|marquee|math|' +
  'meta|meter|nav|noscript|object|ol|optgroup|option|output|p|param|picture|pre|progress|q|s|samp|script|section|' +
  'select|small|source|span|strike|strong|style|sub|summary|sup|svg|table|tbody|td|template|textarea|tfoot|th|thead|' +
  'time|title|tr|track|u|ul|var|video|wbr';
const RAW_HTML = new RegExp(`</?(?:${HTML_TAG_NAMES})(?=[\\s/>])[^<>]*>`, 'i');

// Why a markdown copy must not be saved (an HTML comment, an image or raw HTML outside code), or null when it is fine.
// Comments can hide instructions and images can fetch remote content, so such a copy falls back to the page text.
export function markdownSafetyProblem(markdown) {
  const prose = String(markdown ?? '')
    .replace(/^(```|~~~)[^\n]*\n[\s\S]*?^\1[ \t]*$/gm, '')
    .replace(/`[^`\n]*`/g, '');
  if (prose.includes('<!--')) return 'an HTML comment';
  if (prose.includes('![')) return 'an image';
  if (RAW_HTML.test(prose)) return 'raw HTML';
  return null;
}


