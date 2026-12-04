#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  isTransientThreadPath,
  MIN_ANSWER_CHARS,
  MAX_MALFORMED_CHARS,
  REFRESH_HINT,
  STOP_LABEL,
  LOGIN_LABEL,
  USAGE,
  UsageError,
  browserEnv,
  captureCommand,
  chipsCoverFiles,
  chromiumFallback,
  completionStep,
  composerMatches,
  defaultStoragePath,
  hasAuthCookie,
  hasSelectionState,
  headedFor,
  isEmptyAnswer,
  isMalformedAnswer,
  isOnSite,
  isRefusedModel,
  isSelected,
  limitBannerText,
  markdownMatchesAnswer,
  markdownSafetyProblem,
  matchModelItems,
  menuItemLabel,
  normaliseWhitespace,
  originOf,
  parseArgs,
  queryLengthProblem,
  resolveBaseUrl,
  resolveLoginGraceMs,
  resolveLoginTimeoutMs,
  resolveMaxQueryChars,
  resolvePasteChunkChars,
  resolvePollMs,
  resolveStartTimeoutMs,
  resolveStorageState,
  resolveUiTimeoutMs,
  resolveUnmarkedSettleMs,
  splitPromptChunks,
} from './lib.mjs';
import { findSecrets, isSensitivePath } from './secret-scan.mjs';

const SCRIPTS_DIR = path.dirname(fileURLToPath(import.meta.url));
const POLL_MS = resolvePollMs();
const UNMARKED_SETTLE_MS = resolveUnmarkedSettleMs();
const UI_TIMEOUT_MS = resolveUiTimeoutMs();
const START_TIMEOUT_MS = resolveStartTimeoutMs();
const LOGIN_TIMEOUT_MS = resolveLoginTimeoutMs();
const LOGIN_GRACE_MS = resolveLoginGraceMs();
const NAVIGATION_TIMEOUT_MS = Math.max(UI_TIMEOUT_MS, 60_000);
const MENU_WAIT_MS = Math.min(UI_TIMEOUT_MS, 5_000); // how long a click on the model button may take to open the menu
const UI_ATTEMPTS = 3; // a UI step a dialog or overlay interrupted is tried again, up to this many times in all
const UI_STEP_MS = 200; // how often UI state is re-read while waiting for something to appear
const SETTLE_MS = 400; // menus and toggles need a moment to re-render
const COMPOSER_SETTLE_MS = 1000; // time given to the composer before reading the prompt back
const PASTE_SETTLE_MS = 400; // short settle after each pasted chunk, so the page can insert it or convert it
const MAX_SCANNED_ATTACHMENT_BYTES = 20 * 1024 * 1024;
const VIEWPORT = { width: 1400, height: 1000 };
const USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
const MODEL_BUTTON = /^(Model|Best|GPT|Gemini|Claude|Sonnet|Opus|Kimi|GLM|Grok|Nemotron|Sonar|R1|o\d)/;
const ANSWER_BLOCK = '[id^="markdown-content"], [class~="group/final-text"] .prose';
const COMPOSER = '#ask-input, [contenteditable=true], textarea';
const COMPOSER_AREA_DEPTH = 8;
const MODE_NAMES = ['Search', 'Computer', 'Labs'];
const STATUS_TEXT = /^\s*(Researching|Thinking|Searching)\b/;
const ANCHOR_KEY = '__perplexityDriverAnchor';
const OUTPUT_SUFFIXES = ['', '.meta.json', '.partial.md', '.before.png', '.after.png'];

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const baseUrl = () => resolveBaseUrl();


class Submitted extends Error {
  constructor(message) {
    super(message);
    this.name = 'Submitted';
    this.exitCode = 3;
  }
}

class UiStepFailed extends Error {}

const run = {
  command: null,
  outFile: null,
  meta: null, // the meta as it stands; written to <out>.meta.json by writeMeta
  submitted: false, // Enter was pressed (ask), or the thread already holds the prompt (capture)
  partial: '', // the answer text last seen
  browser: null,
  interrupted: null, // the signal's name, once one arrived
};

function writeOutput(file, data) {
  fs.writeFileSync(file, data, { mode: 0o600 });
  fs.chmodSync(file, 0o600);
}

function writeMetaFile(meta) {
  run.meta = meta;
  writeOutput(run.outFile + '.meta.json', JSON.stringify({ ...meta, at: new Date().toISOString() }, null, 2));
}

function writeMeta(fields) {
  if (run.interrupted) return;
  writeMetaFile({ ...run.meta, ...fields });
}

function startOutputs(outFile, { keepMeta = false } = {}) {
  run.outFile = outFile;
  fs.mkdirSync(path.dirname(path.resolve(outFile)), { recursive: true });
  for (const suffix of OUTPUT_SUFFIXES) {
    if (keepMeta && suffix === '.meta.json') continue;
    fs.rmSync(outFile + suffix, { force: true });
  }
}

function refuse(message) {
  if (run.outFile) writeMeta({ status: 'refused', error: message });
  return new Error(message);
}

function installSignalHandlers() {
  for (const [signal, code] of [['SIGINT', 130], ['SIGTERM', 143]]) process.on(signal, () => onSignal(signal, code));
}

function onSignal(signal, code) {
  if (run.interrupted) process.exit(code); // a second signal: stop at once
  run.interrupted = signal;
  process.on('unhandledRejection', () => {});
  try {
    recordInterrupt(signal);
  } catch (err) {
    console.error(`error: could not record the interrupted run: ${err.message}`);
  }
  const closing = run.browser ? run.browser.close().catch(() => {}) : Promise.resolve();
  Promise.race([closing, sleep(5_000)]).finally(() => process.exit(code));
}

function recordInterrupt(signal) {
  if (!run.outFile || !run.meta) {
    console.error(`interrupted by ${signal}`);
    return;
  }
  if (['ok', 'empty', 'malformed'].includes(run.meta.status)) {
    console.error(`interrupted by ${signal} after the answer was saved to ${run.outFile}`);
    return;
  }
  if (run.submitted) {
    if (run.partial) writeOutput(run.outFile + '.partial.md', run.partial);
    writeMetaFile({ ...run.meta, status: 'submitted', interrupted: signal, chars: run.partial.length });
    const thread = run.meta.thread;
    console.error(
      `error: interrupted by ${signal}; the prompt was submitted, so do not resend` +
        (thread ? `: run \`${captureCommand(thread, run.outFile)}\` to fetch the answer` : ''),
    );
  } else {
    writeMetaFile({ ...run.meta, status: 'refused', interrupted: signal, error: `interrupted by ${signal} before the prompt was sent` });
    console.error(`error: interrupted by ${signal} before the prompt was sent; nothing was submitted`);
  }
}


async function loadPlaywright() {
  try {
    return await import('playwright');
  } catch (err) {
    if (err?.code === 'ERR_MODULE_NOT_FOUND') {
      throw new Error(`Playwright is not installed next to the driver: run npm ci in ${SCRIPTS_DIR}`);
    }
    throw err;
  }
}

async function launch(command) {
  const { chromium } = await loadPlaywright();
  const headed = headedFor(command);
  const options = { headless: !headed, env: browserEnv(process.env), handleSIGINT: false, handleSIGTERM: false, handleSIGHUP: false };
  try {
    return await chromium.launch(options);
  } catch (err) {
    if (!/Executable doesn't exist/i.test(err.message)) throw err;
    const executablePath = chromiumFallback({ headed });
    if (!executablePath) throw err;
    console.error(`note: Playwright's own Chromium build is missing; using ${executablePath}`);
    return chromium.launch({ ...options, executablePath });
  }
}

async function waitUntil(check, timeoutMs, intervalMs = UI_STEP_MS) {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    if (await check()) return true;
    if (Date.now() >= deadline) return false;
    await sleep(intervalMs);
  }
}

const isClosedError = (page, err) =>
  page.isClosed() || /has been closed|Target closed|browser has disconnected/i.test(err?.message ?? '');


function composerArea(page) {
  return page.locator(COMPOSER).first()
    .locator(`xpath=ancestor::*[position() <= ${COMPOSER_AREA_DEPTH}]`)
    .filter({ has: page.locator('button').filter({ hasText: MODEL_BUTTON }) })
    .filter({ hasNot: page.locator(ANSWER_BLOCK) })
    .last();
}

function modelButton(page) {
  return composerArea(page).locator('button').filter({ hasText: MODEL_BUTTON }).first();
}

function modeControl(page, name) {
  const pattern = new RegExp(`^${name}$`);
  const area = composerArea(page);
  return area.getByRole('radio', { name: pattern }).or(area.getByRole('button', { name: pattern })).first();
}

const modelMenu = (page) => page.locator('[role=menu]').first();
const modelItems = (page) => page.locator('[role=menuitemradio]');

async function openMenu(page) {
  const menu = modelMenu(page);
  if (await menu.isVisible().catch(() => false)) return;
  const button = modelButton(page);
  if ((await button.count()) === 0) throw new Error('could not find the model button next to the composer; nothing was sent');
  await button.click();
  try {
    await menu.waitFor({ state: 'visible', timeout: MENU_WAIT_MS });
  } catch {
    throw new UiStepFailed('the model menu did not open');
  }
}

async function openSettledMenu(page) {
  await openMenu(page);
  if (await declineConsent(page)) await openMenu(page);
}

async function closeMenus(page) {
  for (let i = 0; i < 2; i++) await page.keyboard.press('Escape').catch(() => {});
  await modelMenu(page).waitFor({ state: 'hidden', timeout: UI_TIMEOUT_MS }).catch(() => {});
}

async function withRetries(page, step) {
  let last;
  for (let attempt = 1; attempt <= UI_ATTEMPTS; attempt++) {
    try {
      return await step();
    } catch (err) {
      if (!(err instanceof UiStepFailed) && err?.name !== 'TimeoutError') throw err;
      last = err;
      await declineConsent(page).catch(() => {});
      await closeMenus(page);
    }
  }
  throw last;
}

async function selectionOf(locator) {
  return {
    ariaChecked: await locator.getAttribute('aria-checked'),
    ariaPressed: await locator.getAttribute('aria-pressed'),
    dataState: await locator.getAttribute('data-state'),
  };
}

async function selectSearchMode(page) {
  return withRetries(page, async () => {
    const search = modeControl(page, 'Search');
    if ((await search.count()) === 0) return 'unverified';
    if (!isSelected(await selectionOf(search))) {
      await search.click();
      await sleep(SETTLE_MS);
    }
    if (!hasSelectionState(await selectionOf(search))) {
      throw new Error('could not verify Search mode: the Search control exposes no selection state');
    }
    const active = [];
    for (const name of MODE_NAMES) {
      const control = modeControl(page, name);
      if ((await control.count()) > 0 && isSelected(await selectionOf(control))) active.push(name);
    }
    if (active.length !== 1 || active[0] !== 'Search') {
      const shown = active.length ? active.map((name) => `"${name}"`).join(' and ') : 'an unknown';
      throw new UiStepFailed(`Search mode did not stick: the page is in ${shown} mode, so nothing was sent.`);
    }
    return 'search';
  });
}

async function exactModelItem(page, model) {
  const matches = matchModelItems(await modelItems(page).allInnerTexts(), model);
  if (matches.length === 1) return matches[0];
  await closeMenus(page);
  if (matches.length === 0) {
    throw new Error(`Model not selectable on this plan: ${model} (no menu item has exactly that label; run \`node ask.mjs list\`)`);
  }
  throw new Error(
    `Model label "${model}" matches ${matches.length} items in the model menu, so the pick would be a guess; nothing was ` +
      'sent (run `node ask.mjs list`).',
  );
}

async function checkedModelLabels(page, model) {
  const checked = page.locator('[role=menuitemradio][aria-checked=true]');
  let labels = [];
  await waitUntil(async () => {
    labels = (await checked.allInnerTexts()).map(menuItemLabel);
    return labels.length === 1 && labels[0] === normaliseWhitespace(model);
  }, Math.min(UI_TIMEOUT_MS, 3_000));
  return labels;
}

async function selectModel(page, model) {
  await openSettledMenu(page);
  const index = await exactModelItem(page, model);
  await modelItems(page).nth(index).click();
  await sleep(SETTLE_MS);
  await closeMenus(page);
  await openSettledMenu(page);
  const checked = await checkedModelLabels(page, model);
  await closeMenus(page);
  if (checked.length !== 1 || checked[0] !== normaliseWhitespace(model)) {
    const shown = checked.length ? checked.map((label) => `"${label}"`).join(' and ') : 'no model';
    throw new UiStepFailed(`Model switch did not apply: wanted "${model}", but the menu shows ${shown} checked.`);
  }
}

async function thinkingPass(page, model, { fix, wantThinking }) {
  await openSettledMenu(page);
  const item = modelItems(page).nth(await exactModelItem(page, model));
  if ((await item.getAttribute('aria-checked')) !== 'true') {
    await closeMenus(page);
    throw new UiStepFailed(`Model switch did not apply: "${model}" is not checked in the menu.`);
  }
  await item.hover();
  await sleep(SETTLE_MS);
  const toggle = page.locator('[role=menuitemcheckbox]').filter({ hasText: 'Thinking' }).last();
  if ((await toggle.count()) === 0) {
    await closeMenus(page);
    return 'n/a';
  }
  let selection = await selectionOf(toggle);
  if (!hasSelectionState(selection)) {
    await closeMenus(page);
    throw new Error(`the Thinking toggle exposes no on/off state, so it cannot be verified for ${model}; nothing was sent.`);
  }
  const locked = (await toggle.getAttribute('aria-disabled')) === 'true';
  if (fix && !locked && isSelected(selection) !== wantThinking) {
    await toggle.click();
    await sleep(SETTLE_MS);
    if ((await toggle.count()) === 0) throw new UiStepFailed('the Thinking toggle went away before its state could be read');
    selection = await selectionOf(toggle);
  }
  await closeMenus(page);
  return String(isSelected(selection));
}

async function setModelAndThinking(page, model, wantThinking) {
  await withRetries(page, () => selectModel(page, model));
  await withRetries(page, () => thinkingPass(page, model, { fix: true, wantThinking }));
  const thinking = await withRetries(page, () => thinkingPass(page, model, { fix: false, wantThinking }));
  if (wantThinking && thinking === 'false') {
    throw new Error(`Thinking could not be enabled for ${model}; the toggle stayed off, so nothing was sent.`);
  }
  if (!wantThinking && thinking === 'true') {
    throw new Error(`Thinking could not be turned off for ${model}; nothing was sent.`);
  }
  return thinking;
}

function leafTexts(page) {
  return page.evaluate(() =>
    [...document.body.querySelectorAll('*')]
      .filter((el) => el.children.length === 0 && !['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE'].includes(el.tagName))
      .map((el) => el.textContent ?? ''),
  );
}

function addedTexts(before, after) {
  const counts = new Map();
  for (const text of before) counts.set(text, (counts.get(text) ?? 0) + 1);
  return after.filter((text) => {
    const n = counts.get(text) ?? 0;
    if (n === 0) return true;
    counts.set(text, n - 1);
    return false;
  });
}

async function attachFiles(page, files) {
  const before = await leafTexts(page);
  await page.locator('input[type=file]').first().setInputFiles(files);
  const names = files.map((file) => path.basename(file));
  const newChips = async () => addedTexts(before, await leafTexts(page));
  const shown = await waitUntil(async () => chipsCoverFiles(await newChips(), names), UI_TIMEOUT_MS);
  if (shown) return;
  const chips = await newChips();
  const missing = names.find((_, i) => !chipsCoverFiles(chips, names.slice(0, i + 1)));
  throw new Error(`attachment not shown in the page: ${missing ?? names.join(', ')}; refusing to send`);
}

async function clearComposer(page, composer) {
  await composer.click();
  await page.keyboard.press('ControlOrMeta+A');
  await page.keyboard.press('Delete');
}

const PASTE_CHIP = 'paste.txt';

async function countPasteChips(page) {
  return page.getByText(PASTE_CHIP, { exact: true }).count();
}

async function removePasteChips(page) {
  for (let attempt = 0; attempt < 5; attempt++) {
    const chip = page.getByText(PASTE_CHIP, { exact: true }).first();
    if ((await chip.count()) === 0) return;
    const remove = chip.locator('xpath=..').getByRole('button', { name: /^(remove|delete|close|dismiss)\b/i });
    if ((await remove.count()) === 0) return;
    await remove.first().click();
    await sleep(SETTLE_MS);
  }
}

async function refuseIfPasteConverted(page, composer, chipsBefore, when) {
  if ((await countPasteChips(page)) <= chipsBefore) return;
  await clearComposer(page, composer);
  await removePasteChips(page);
  throw new Error(
    `the page turned a long paste into a paste.txt attachment ${when} instead of inserting the text; refusing to send`,
  );
}

async function writeClipboard(page, text) {
  try {
    await page.evaluate((value) => navigator.clipboard.writeText(value), text);
    return true;
  } catch (err) {
    if (isClosedError(page, err)) throw err;
    return false;
  }
}

async function pasteChunk(page, composer, chunk, first) {
  if (!(await writeClipboard(page, chunk))) return false;
  if (first) await composer.click();
  await page.keyboard.press('ControlOrMeta+V');
  return true;
}

const sameText = (readBack, expected) => normaliseWhitespace(readBack) === normaliseWhitespace(expected);

async function enterPrompt(page, composer, prompt, chipsBefore) {
  if (normaliseWhitespace(await composer.innerText()) !== '') await clearComposer(page, composer);
  let typed = '';
  let pasted = true;
  for (const [index, chunk] of splitPromptChunks(prompt, resolvePasteChunkChars()).entries()) {
    if (!(await pasteChunk(page, composer, chunk, index === 0))) {
      pasted = false;
      break;
    }
    typed += chunk;
    await sleep(PASTE_SETTLE_MS);
    await refuseIfPasteConverted(page, composer, chipsBefore, 'while entering the prompt');
    if (!sameText(await composer.innerText(), typed)) break;
  }
  if (pasted) {
    await sleep(COMPOSER_SETTLE_MS);
    await refuseIfPasteConverted(page, composer, chipsBefore, 'while entering the prompt');
    const readBack = await composer.innerText();
    if (sameText(readBack, prompt) && composerMatches(readBack, prompt)) return 'paste';
  }

  await clearComposer(page, composer);
  await composer.evaluate((el, text) => {
    el.focus();
    document.execCommand('insertText', false, text);
  }, prompt);
  await sleep(COMPOSER_SETTLE_MS);
  await refuseIfPasteConverted(page, composer, chipsBefore, 'while entering the prompt');
  if (composerMatches(await composer.innerText(), prompt)) return 'insertText';

  await clearComposer(page, composer);
  throw new Error('could not enter the prompt into the composer (paste and insertText both failed); refusing to send');
}


function answerProbe({ action, selector, composer, key, anchor, answersBefore, latestOnly }) {
  const top = [...document.querySelectorAll(selector)].filter((el) => !el.parentElement?.closest(selector));
  const signature = (el) => {
    const text = String(el.innerText ?? '').replace(/\s+/g, ' ').trim();
    let hash = 5381;
    for (let i = 0; i < text.length; i++) hash = (Math.imul(hash, 33) ^ text.charCodeAt(i)) >>> 0;
    return `${text.length}:${hash.toString(16)}`;
  };
  if (action === 'snapshot') {
    const last = top.at(-1) ?? null;
    window[key] = last;
    return { count: top.length, last: last ? { id: last.id, sig: signature(last) } : null };
  }
  const following = (a, b) => b !== a && !a.contains(b) && Boolean(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING);
  let added;
  const remembered = window[key];
  if (latestOnly) added = top.slice(-1);
  else if (remembered && remembered.isConnected) added = top.filter((b) => following(remembered, b));
  else {
    const found = anchor ? top.filter((b) => b.id === anchor.id && signature(b) === anchor.sig).at(-1) : null;
    added = found ? top.filter((b) => following(found, b)) : top.slice(answersBefore ?? 0);
  }
  const ownCopy = (block) => {
    let node = block.parentElement;
    for (let depth = 0; node && depth < 6; depth++, node = node.parentElement) {
      if (node.matches(composer) || node.querySelector(composer)) return null;
      if (top.some((b) => b !== block && node.contains(b))) return null;
      const button = [...node.querySelectorAll('button')].find((b) =>
        following(block, b) && /^copy$/i.test((b.getAttribute('aria-label') || b.innerText || '').trim()));
      if (button) return button;
    }
    return null;
  };
  const newest = added.at(-1) ?? null;
  const copy = newest ? ownCopy(newest) : null;
  if (action === 'copy') {
    if (!copy) return false;
    copy.click();
    return true;
  }
  return { texts: added.map((b) => b.innerText), copyRow: Boolean(copy), count: top.length };
}

const probe = (page, action, before = {}) =>
  page.evaluate(answerProbe, {
    action,
    selector: ANSWER_BLOCK,
    composer: COMPOSER,
    key: ANCHOR_KEY,
    anchor: before.lastAnswerBefore ?? null,
    answersBefore: before.answersBefore ?? 0,
    latestOnly: Boolean(before.latestOnly),
  });

async function snapshotAnswers(page) {
  let state = { last: null, stable: 0 };
  const deadline = Date.now() + UI_TIMEOUT_MS;
  for (;;) {
    const { count } = await probe(page, 'read', { latestOnly: true });
    state = completionStep(state, { text: String(count), busy: false });
    if (state.done || Date.now() >= deadline) break;
    await sleep(UI_STEP_MS);
  }
  const { count, last } = await probe(page, 'snapshot');
  return { answersBefore: count, lastAnswerBefore: last };
}

async function chromeBannerText(page) {
  const texts = await page.evaluate(
    ([excluded]) => [...document.body.querySelectorAll('*')]
      .filter((el) => !el.closest(excluded) && /characters over the limit/i.test(el.textContent))
      .filter((el) => ![...el.children].some((child) => /characters over the limit/i.test(child.textContent)))
      .map((el) => el.textContent),
    [`${ANSWER_BLOCK}, ${COMPOSER}, script, style, noscript, template`],
  );
  return limitBannerText(texts.join('\n'));
}

function stopControl(page) {
  return page.getByRole('button', { name: STOP_LABEL });
}

function statusCount(page) {
  return page.getByText(STATUS_TEXT).count();
}

async function responseStarted(page, before) {
  return (await probe(page, 'read', before)).texts.length > 0 || (await stopControl(page).count()) > 0;
}

async function promptTaken(page, composer, before) {
  if ((await composer.innerText({ timeout: 1_000 }).catch(() => 'x')).trim() === '') return true;
  const url = page.url();
  if (url !== before.urlBefore && /\/search\/[^/?#]+/.test(new URL(url).pathname)) return true;
  return (await statusCount(page)) > before.statusBefore;
}

async function waitForPromptTaken(page, composer, before, shotPath) {
  let banner = null;
  const taken = await waitUntil(async () => {
    if ((await responseStarted(page, before)) || (await promptTaken(page, composer, before))) return true;
    banner = await chromeBannerText(page);
    return banner !== null;
  }, UI_TIMEOUT_MS);
  if (banner) {
    const shot = await screenshotTo(page, shotPath);
    return refuse(`the page refused the query: "${banner}"; the prompt was not submitted${shot ? `; screenshot: ${shot}` : ''}`);
  }
  if (!taken) throw await notSubmitted(page, 'no response started after sending; the prompt was not submitted', shotPath);
  return null;
}

const isSettledThread = (url) => {
  const { pathname } = new URL(url);
  return /^\/search\/[^/?#]+/.test(pathname) && !isTransientThreadPath(pathname);
};
async function settledThreadUrl(page, ms = Math.min(UI_TIMEOUT_MS, 10_000)) {
  if (!page.isClosed()) await waitUntil(() => isSettledThread(page.url()), ms);
  return page.isClosed() ? run.meta.thread : page.url();
}

async function refreshThread(page) {
  if (run.meta.thread && isSettledThread(run.meta.thread)) return;
  const url = await settledThreadUrl(page).catch(() => null);
  if (url && isSettledThread(url)) run.meta.thread = url;
}

class StartTimeout extends Error {}

class AnswerTimeout extends Error {
  constructor(timeoutMin, partial) {
    super(`timed out after ${timeoutMin} minutes waiting for the answer`);
    this.name = 'AnswerTimeout';
    this.timeoutMin = timeoutMin;
    this.partial = partial;
  }
}

class PageClosed extends Error {
  constructor(cause, partial) {
    super(`the browser page closed while waiting for the answer (${String(cause?.message ?? cause).split('\n')[0]})`);
    this.name = 'PageClosed';
    this.partial = partial;
  }
}

async function waitForAnswer(page, before, timeoutMin, { acceptFinished = false } = {}) {
  const deadline = Date.now() + timeoutMin * 60_000;
  let state = { last: null, stable: 0 };
  let finishedText = null;
  let first = true;
  for (;;) {
    try {
      const { texts, copyRow } = await probe(page, 'read', before);
      const text = texts.join('\n\n');
      run.partial = text;
      const busy = (await stopControl(page).count()) > 0;
      const finished = !busy && copyRow && text.trim() !== '';
      if (finished) finishedText = text;
      if (first && acceptFinished && finished) return text;
      first = false;
      state = completionStep(state, { text, busy, finished, now: Date.now() }, { unmarkedSettleMs: UNMARKED_SETTLE_MS });
    } catch (err) {
      if (!isClosedError(page, err)) throw err;
      if (finishedText !== null) return finishedText;
      throw new PageClosed(err, run.partial);
    }
    if (state.done) return state.last;
    if (Date.now() >= deadline) throw new AnswerTimeout(timeoutMin, run.partial);
    await sleep(POLL_MS);
  }
}

async function copiedMarkdown(page, before, answer) {
  try {
    await writeClipboard(page, '');
    if (!(await probe(page, 'copy', before))) return null;
    let clip = '';
    await waitUntil(async () => {
      clip = await readClipboard(page);
      return clip !== '';
    }, UI_TIMEOUT_MS);
    if (!markdownMatchesAnswer(clip, answer)) return null;
    const problem = markdownSafetyProblem(clip);
    if (problem) {
      console.error(`note: the markdown copy carries ${problem}; saving the page text instead`);
      return null;
    }
    return clip;
  } catch {
    return null;
  }
}

async function readClipboard(page) {
  return page.evaluate(() => navigator.clipboard.readText()).catch(() => '');
}

async function screenshotTo(page, file) {
  try {
    writeOutput(file, await page.screenshot());
    return file;
  } catch {
    return null;
  }
}

async function notSubmitted(page, message, shotPath) {
  const shot = await screenshotTo(page, shotPath);
  return new Error(shot ? `${message}; screenshot: ${shot}` : message);
}

const doNotResend = (thread, outFile, when = 'to fetch the answer') =>
  `do not resend: run \`${captureCommand(thread, outFile)}\` ${when}`;

async function recordStartTimeout(page, outFile) {
  await refreshThread(page);
  writeMeta({ status: 'timeout', chars: 0 });
  const shot = await screenshotTo(page, outFile + '.after.png');
  return new Submitted(
    `the prompt was submitted but no response started within ${Math.round(START_TIMEOUT_MS / 1000)} s; the model may ` +
      `still be working, so ${doNotResend(run.meta.thread, outFile)}${shot ? `; screenshot: ${shot}` : ''}`,
  );
}

async function recordTimeout(page, outFile, failure, { capture = false } = {}) {
  await refreshThread(page);
  const partialPath = outFile + '.partial.md';
  writeOutput(partialPath, failure.partial ?? '');
  writeMeta({ status: failure instanceof PageClosed ? 'closed' : 'timeout', chars: (failure.partial ?? '').length });
  const shot = await screenshotTo(page, outFile + '.after.png');
  const evidence = [`partial answer: ${partialPath}`, shot ? `screenshot: ${shot}` : null].filter(Boolean).join('; ');
  const what = capture && failure instanceof AnswerTimeout
    ? `no complete new answer in the thread after ${failure.timeoutMin} minutes; it may still be running. Capture again later`
    : failure.message;
  return new Submitted(
    `${what}; the answer was not saved; ${evidence}. The prompt was submitted, so ${doNotResend(run.meta.thread, outFile, 'later')}`,
  );
}

function submittedFailure(err, outFile) {
  writeMeta({ status: 'submitted', error: err.message });
  return new Submitted(`${err.message}; the prompt was submitted, so ${doNotResend(run.meta.thread, outFile, 'later')}`);
}


const loginControlShown = async (page) => (await page.getByRole('button', { name: LOGIN_LABEL }).count()) > 0;
const notSignedIn = () => new Error(`Not signed in: the session has no Perplexity login, or it has expired. ${REFRESH_HINT}`);

async function checkSignedIn(page) {
  if (!hasAuthCookie(await page.context().cookies(baseUrl())) || (await loginControlShown(page))) throw notSignedIn();
}

async function ensureSignedIn(page, loadedAt) {
  if (await waitUntil(() => loginControlShown(page), Math.max(loadedAt + LOGIN_GRACE_MS - Date.now(), 0))) throw notSignedIn();
}

async function isSignedIn(page) {
  if (!hasAuthCookie(await page.context().cookies(baseUrl()))) return false;
  return !(await loginControlShown(page)) && (await page.locator(COMPOSER).count()) > 0;
}

const CONSENT_DECLINE = /^(decline( optional| all)?|reject( all| optional)?|(only )?necessary( only)?|essential only)$/i;
const consentDecline = (page) => page.locator('[role=dialog]').getByRole('button', { name: CONSENT_DECLINE }).first();

async function declineConsent(page) {
  const decline = consentDecline(page);
  if (!(await decline.isVisible().catch(() => false))) return false;
  await decline.click({ force: true }).catch(() => {});
  await sleep(SETTLE_MS);
  return true;
}

async function withSession({ command, url, storageState }, fn) {
  const browser = await launch(command);
  run.browser = browser;
  try {
    const context = await browser.newContext({ storageState, viewport: VIEWPORT, userAgent: USER_AGENT });
    context.setDefaultTimeout(UI_TIMEOUT_MS);
    context.setDefaultNavigationTimeout(NAVIGATION_TIMEOUT_MS);
    const page = await context.newPage();
    await page.addLocatorHandler(consentDecline(page), (decline) => decline.click().catch(() => {}));
    await page.goto(url ?? baseUrl(), { waitUntil: 'domcontentloaded' });
    if (!isOnSite(page.url(), baseUrl())) {
      throw new Error(`the page moved off the base site to ${originOf(page.url())}; refusing to continue`);
    }
    await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: originOf(page.url()) });
    const loadedAt = Date.now();
    const composer = page.locator(COMPOSER).first();
    try {
      await composer.waitFor({ state: 'visible', timeout: UI_TIMEOUT_MS });
    } catch {
      throw new Error('the Perplexity composer did not appear; the page may have changed or the session expired');
    }
    await sleep(SETTLE_MS);
    await checkSignedIn(page);
    await declineConsent(page);
    return await fn(page, { ensureSignedIn: () => ensureSignedIn(page, loadedAt) });
  } finally {
    run.browser = null;
    await browser.close().catch(() => {});
  }
}


async function listModels(page, session) {
  await session.ensureSignedIn();
  await withRetries(page, () => openSettledMenu(page));
  const selectable = await modelItems(page).allInnerTexts();
  const upsell = await page.locator('[role=menu] [role=menuitem]').allInnerTexts();
  console.log('SELECTABLE:\n' + selectable.map((t) => '  ' + t.split('\n')[0]).join('\n'));
  console.log('NOT ON THIS PLAN (upgrade items):\n' + upsell.map((t) => '  ' + t.split('\n')[0]).join('\n'));
}

function scannableText(file) {
  const stat = fs.statSync(file);
  if (stat.size > MAX_SCANNED_ATTACHMENT_BYTES) return null;
  const data = fs.readFileSync(file);
  if (data.subarray(0, 8192).includes(0)) return null;
  return data.toString('utf8');
}

function sensitiveFindings(prompt, attachments) {
  const where = (findings) => findings.map((f) => `${f.type} on line ${f.line}`).join(', ');
  const problems = [];
  const inPrompt = findSecrets(prompt);
  if (inPrompt.length) problems.push(`the prompt contains likely secrets (${where(inPrompt)})`);
  for (const file of attachments) {
    const name = path.basename(file);
    if (isSensitivePath(file)) {
      problems.push(`attachment ${name} is a sensitive file`);
      continue;
    }
    const text = scannableText(file);
    const found = text === null ? [] : findSecrets(text);
    if (found.length) problems.push(`attachment ${name} contains likely secrets (${where(found)})`);
  }
  return problems;
}

async function ask(opts) {
  const { model, promptFile, outFile, thread, timeoutMin, thinking: wantThinking, allowSensitive } = opts;
  const attachments = opts.attachments.map((file) => path.resolve(file));
  startOutputs(outFile);
  run.meta = {
    status: null,
    requestedModel: model,
    model: null,
    thinking: null,
    mode: null,
    attachments: attachments.map((file) => path.basename(file)),
    thread: null,
    answersBefore: null,
    chars: 0,
  };

  if (isRefusedModel(model)) {
    throw refuse(`refused: "${model}" is not used by this skill (Nemotron models and the generic "Best" label are excluded).`);
  }
  let prompt;
  try {
    prompt = fs.readFileSync(promptFile, 'utf8');
  } catch (err) {
    throw new Error(`cannot read prompt file ${promptFile}: ${err.code ?? err.message}`);
  }
  if (prompt.trim() === '') throw new Error(`prompt file is empty: ${promptFile}`);
  const tooLong = queryLengthProblem(prompt.length, resolveMaxQueryChars());
  if (tooLong) throw refuse(tooLong);
  for (const file of attachments) {
    if (!fs.existsSync(file)) throw new Error(`attachment not found: ${file}`);
  }
  if (!allowSensitive) {
    const problems = sensitiveFindings(prompt, attachments);
    if (problems.length) {
      throw refuse(
        `refused: ${problems.join('; ')}; nothing was sent. Remove them, or rerun with --allow-sensitive only after the ` +
          'user agrees.',
      );
    }
  }
  const { storageState } = resolveStorageState();

  return withSession({ command: 'ask', url: thread ?? undefined, storageState }, async (page, session) => {
    const composer = page.locator(COMPOSER).first();
    const mode = await selectSearchMode(page);
    const thinking = await setModelAndThinking(page, model, wantThinking);
    const label = (await modelButton(page).innerText()).trim();
    console.log(`verified model: ${label} | thinking: ${thinking} | mode: ${mode}`);
    Object.assign(run.meta, { model: label, thinking, mode });

    if (attachments.length) await attachFiles(page, attachments);
    const chipsBefore = await countPasteChips(page);
    await declineConsent(page);
    await enterPrompt(page, composer, prompt, chipsBefore);

    const snapshot = await snapshotAnswers(page);
    const before = { ...snapshot, urlBefore: page.url(), statusBefore: await statusCount(page) };
    Object.assign(run.meta, { answersBefore: before.answersBefore, lastAnswerBefore: before.lastAnswerBefore });
    await screenshotTo(page, outFile + '.before.png');
    await session.ensureSignedIn();
    await composer.click();
    await refuseIfPasteConverted(page, composer, chipsBefore, 'before sending');
    run.submitted = true; // from here an interruption may leave the prompt in the thread
    await page.keyboard.press('Enter');
    let refusal;
    try {
      refusal = await waitForPromptTaken(page, composer, before, outFile + '.after.png');
    } catch (err) {
      if (isClosedError(page, err)) {
        run.meta.thread = page.url();
        throw await recordTimeout(page, outFile, new PageClosed(err, ''));
      }
      run.submitted = false;
      throw err;
    }
    if (refusal) {
      run.submitted = false;
      throw refusal;
    }

    const threadUrl = await settledThreadUrl(page);
    writeMeta({ status: 'submitted', thread: threadUrl });
    console.log(`thread: ${threadUrl}`);
    let answer;
    try {
      if (!(await waitUntil(() => responseStarted(page, before), START_TIMEOUT_MS))) throw new StartTimeout();
      answer = await waitForAnswer(page, before, timeoutMin);
    } catch (err) {
      if (err instanceof StartTimeout) throw await recordStartTimeout(page, outFile);
      if (err instanceof AnswerTimeout || err instanceof PageClosed) throw await recordTimeout(page, outFile, err);
      if (isClosedError(page, err)) throw await recordTimeout(page, outFile, new PageClosed(err, run.partial));
      throw submittedFailure(err, outFile);
    }
    await saveAnswer(page, outFile, answer, before, { printedThread: threadUrl });
  });
}

async function saveAnswer(page, outFile, answer, before, { printedThread = null } = {}) {
  const finalUrl = page.url();
  const save = (text, format) => {
    const status = isEmptyAnswer(text) ? 'empty' : isMalformedAnswer(text) ? 'malformed' : 'ok';
    writeOutput(outFile, text);
    writeMeta({ status, thread: finalUrl, chars: text.length, format, error: undefined });
    return status;
  };
  let text = answer;
  let format = 'text';
  let status = save(text, format);
  if (!page.isClosed()) {
    const markdown = await copiedMarkdown(page, before, answer);
    if (markdown !== null) {
      text = markdown;
      format = 'markdown';
      status = save(text, format);
    }
    await screenshotTo(page, outFile + '.after.png');
  }
  if (finalUrl !== printedThread) console.log(`thread: ${finalUrl}`);
  console.log(`chars: ${text.length}`);
  console.log(`format: ${format}`);
  if (status === 'empty') {
    throw new Error(
      `empty answer: only ${text.trim().length} characters (minimum ${MIN_ANSWER_CHARS}); the files were written to ${outFile}`,
    );
  }
  if (status === 'malformed') {
    throw new Error(
      `malformed answer: the model returned only a tool call (${text.trim().length} characters, under ` +
        `${MAX_MALFORMED_CHARS}, no prose); the files were written to ${outFile}`,
    );
  }
}

function priorMeta(outFile, thread) {
  let meta;
  try {
    meta = JSON.parse(fs.readFileSync(outFile + '.meta.json', 'utf8'));
  } catch {
    return null;
  }
  if (meta === null || typeof meta !== 'object' || Array.isArray(meta)) return null;
  if (meta.thread) {
    const a = new URL(meta.thread, baseUrl());
    const b = new URL(thread);
    if (a.origin !== b.origin || a.pathname.replace(/\/$/, '') !== b.pathname.replace(/\/$/, '')) {
      console.error(`note: ${outFile}.meta.json is for another thread (${meta.thread}); ignoring it`);
      return null;
    }
  }
  return meta;
}

async function capture(opts) {
  const { thread, outFile, waitMin } = opts;
  const prior = priorMeta(outFile, thread);
  startOutputs(outFile, { keepMeta: true });
  run.meta = { ...(prior ?? {}), thread, chars: 0 };
  run.submitted = true;
  const before = Number.isInteger(prior?.answersBefore)
    ? { answersBefore: prior.answersBefore, lastAnswerBefore: prior.lastAnswerBefore ?? null }
    : { latestOnly: true };
  const { storageState } = resolveStorageState();
  return withSession({ command: 'capture', url: thread, storageState }, async (page, session) => {
    await session.ensureSignedIn();
    const button = modelButton(page);
    const model = (await button.count()) ? (await button.innerText()).trim() : null;
    console.log(`model: ${model ?? 'unknown'}`);
    run.meta = { ...run.meta, model: model ?? run.meta.model ?? null, captured: true };
    let answer;
    try {
      answer = await waitForAnswer(page, before, waitMin, { acceptFinished: true });
    } catch (err) {
      if (err instanceof AnswerTimeout || err instanceof PageClosed) throw await recordTimeout(page, outFile, err, { capture: true });
      if (isClosedError(page, err)) throw await recordTimeout(page, outFile, new PageClosed(err, run.partial), { capture: true });
      throw err;
    }
    await saveAnswer(page, outFile, answer, before);
  });
}

async function login(opts) {
  const out = path.resolve(opts.out ?? defaultStoragePath());
  const seconds = Math.round(LOGIN_TIMEOUT_MS / 1000);
  const browser = await launch('login');
  run.browser = browser;
  try {
    const context = await browser.newContext({ viewport: VIEWPORT, userAgent: USER_AGENT });
    const page = await context.newPage();
    await page.goto(baseUrl(), { waitUntil: 'domcontentloaded' });
    console.error(`Sign in to Perplexity in the browser window. Waiting up to ${seconds} seconds.`);
    const signedIn = await waitUntil(() => isSignedIn(page), LOGIN_TIMEOUT_MS, POLL_MS);
    if (!signedIn) throw new Error(`timed out after ${seconds} seconds waiting for sign-in; nothing was saved`);
    const state = await context.storageState();
    fs.mkdirSync(path.dirname(out), { recursive: true, mode: 0o700 });
    writeOutput(out, JSON.stringify(state, null, 2));
    console.log(out);
  } finally {
    run.browser = null;
    await browser.close().catch(() => {});
  }
}

function checkOutPath(outFile) {
  let stat;
  try {
    stat = fs.statSync(outFile);
  } catch {
    stat = null;
  }
  if (stat?.isDirectory() || /[\\/]$/.test(outFile)) throw new UsageError(`${outFile} is a directory; give a file path for the answer`);
}

async function main(argv) {
  installSignalHandlers();
  resolveBaseUrl(); // fail fast on a malformed PERPLEXITY_BASE_URL
  const opts = parseArgs(argv);
  run.command = opts.command;
  if (opts.outFile !== undefined) checkOutPath(opts.outFile);
  if (opts.command === 'login') return login(opts);
  if (opts.command === 'list') {
    const { storageState } = resolveStorageState();
    return withSession({ command: 'list', storageState }, listModels);
  }
  if (opts.command === 'capture') return capture(opts);
  return ask(opts);
}

try {
  await main(process.argv.slice(2));
} catch (err) {
  if (!run.interrupted) {
    const usage = err instanceof UsageError;
    console.error(`error: ${err.message}`);
    if (usage) console.error(`\n${USAGE}`);
    process.exitCode = usage ? 2 : err.exitCode ?? (run.command === 'capture' ? 3 : 1);
  }
}
