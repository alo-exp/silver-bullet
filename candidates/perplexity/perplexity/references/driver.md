# Driver reference

How `scripts/ask.mjs` and its helpers behave. `SKILL.md` holds the rules for using them; this file holds the detail. `$SKILL` is the skill's base directory.

## Commands

```bash
node "$SKILL/scripts/ask.mjs" list
node "$SKILL/scripts/ask.mjs" login [--out <path>]
node "$SKILL/scripts/ask.mjs" ask "<exact picker label>" <promptFile> <outFile> [--thread <url>] [--attach <file>]... [--no-thinking] [--timeout-min N] [--allow-sensitive]
node "$SKILL/scripts/ask.mjs" capture <threadUrl> <outFile> [--wait-min N]
```

- **`list`** prints the model picker's items. Only SELECTABLE items are on the account's plan. Upgrade items fail to switch silently, so the driver refuses them, along with **Best** (a router) and any model whose name contains **Nemotron**.
- **`ask`** sends one prompt. Without `--thread` it starts a fresh thread; with `--thread <url>` it sends a follow-up in that thread and saves **only the new answer**. Defaults: Thinking on (`--no-thinking` turns it off), a 25-minute answer timeout (`--timeout-min`).
- **`capture`** opens a thread and saves its answer without sending anything.
- **`login`** opens a visible browser for the user to sign in and saves the state with mode 0600. It replaces the file it writes. Prefer `/browser-login-refresh perplexity`, which merges the Perplexity login into the shared store and keeps every other site's login.

## Exit codes and the meta file

| Exit | Meaning |
|---|---|
| `0` | OK: a complete answer was saved |
| `1` | Failed, and nothing was submitted (safe to resend once) |
| `2` | Usage error |
| `3` | The prompt **was** submitted, but no complete answer was saved. Run `capture`; never resend |
| `130` / `143` | Interrupted (SIGINT / SIGTERM). The meta is still written; if the prompt was submitted, its status is `submitted` |

`capture` exits `3` for every failure except a usage error (including "Not signed in"), because it cannot tell whether a resend would be safe.

`<out>.meta.json` is written as soon as the prompt is taken (`status: submitted`) and updated at the end. Its `status` is one of:

| `status` | Meaning |
|---|---|
| `ok` | A complete answer was saved to `<out>` |
| `submitted` | The prompt was taken and no final result was recorded (the run was killed or interrupted) |
| `timeout` | Submitted, but the answer was still running at the timeout, or never started within `PERPLEXITY_START_TIMEOUT_MS` |
| `closed` | Submitted, but the page or browser closed before a finished answer was seen |
| `refused` | Nothing was sent because a deliberate check refused: the secret guard, an unselectable or ambiguous model, an oversize prompt, the page's limit banner, or an interrupt before Enter (`interrupted: true`). Other failures before sending write no meta at all |
| `empty` | The answer has fewer than 40 characters once trimmed |
| `malformed` | The answer is only a tool call (a JSON or `search_web` call under 1,000 characters, no prose) |

Other fields: `thread` (the thread URL), `model` (the composer label after the send), `requestedModel` (the label you passed), `thinking`, `mode`, `attachments`, `answersBefore` (the number of answer blocks in the thread before the send), `chars`, and `format` once an answer is saved. A `timeout`, `closed` or `submitted` run keeps what it saw in `<out>.partial.md`. Act on `status`, not on the exit code alone: `SKILL.md`'s "Recovery order" puts them together.

**Files per run:** `<out>`, `<out>.meta.json`, `<out>.partial.md` (incomplete runs only), `<out>.before.png` and `<out>.after.png`. All are written with mode 0600. At the start of `ask` and `capture`, stale copies of these files for the same `<out>` are removed, so a leftover file never passes for a new result.

## Session

The driver uses the first source it finds:

1. `PERPLEXITY_STORAGE_STATE_FILE`: a path to a storageState file;
2. `BROWSER_STORAGE_STATE_FILE`: a path to a storageState file;
3. `BROWSER_STORAGE_STATE`: the storageState itself, base64 (the cloud variable);
4. `PERPLEXITY_STORAGE_STATE`: the same, base64 (legacy);
5. `~/.config/browser-sessions/storage-state.json`: the shared local store, which holds all the user's site logins;
6. `~/.config/perplexity-skill/storage-state.json` (legacy).

- **Scoping:** the loaded state is cut down in memory to Perplexity before the browser sees it. Cookies and origins are kept only for the base host (from `PERPLEXITY_BASE_URL`, without a leading `www.` or `.`) and its subdomains, so look-alike hosts such as `evilperplexity.ai` or `perplexity.ai.evil.com` are dropped, and other sites' logins never reach the browser. Every `*STORAGE_STATE*` variable is removed from the environment Chromium gets.
- **Signed in** means the state holds Perplexity's NextAuth `session-token` cookie. Without it the driver stops with "Not signed in", even before the page shows Sign In. On the page, "Not signed in" matches only a button labelled exactly "Sign in" or "Log in".
- **Renewal:** `/browser-login-refresh perplexity` renews the login locally and produces the cloud variable. Never print, copy or ask for session values.
- **Cookie banner:** a freshly exported session shows Perplexity's cookie dialog a few seconds after load, over the model menu. The driver always declines optional cookies ("Decline optional" or similar, never "Got it") before it uses the menu or composer. The choice is not written back to the session, so it repeats on every run.

## URLs

`--thread` and `capture` URLs must be on the same origin as `PERPLEXITY_BASE_URL` (default `https://www.perplexity.ai`) and have a `/search/` path. `http:` is accepted only for loopback hosts (the tests' fake page). A new thread first shows a temporary `/search/new/<uuid>` URL, which opens the home page if loaded later; the driver records the settled `/search/<id>` URL in the meta and refuses `/search/new/` URLs. If an old meta still holds one, open the thread from Recents and use its URL.

## Model, Thinking and Search mode

- **Model:** the driver matches the label you pass exactly, after normalising whitespace. It refuses when no item matches or more than one does, and after selecting it confirms that exactly that item is checked. Pass the picker label from `list`, never a family name.
- **Verified line:** each `ask` prints `verified model: <label> | thinking: … | mode: …` before it submits. The label there is the composer button's text (for example "Sonnet 5.5 Thinking"), which differs from the picker label; the meta keeps both (`model`, `requestedModel`).
- **Thinking** is enforced unless `--no-thinking` is given. Some models (Kimi, GLM) have Thinking locked on, which is fine.
- **Search mode** is selected and then verified as the only active mode. `mode: unverified` means the page had no mode control to check: the UI has changed, and the driver needs updating.

## Sending a prompt

- **Size limit:** Perplexity rejects any query over 40,000 characters (`PERPLEXITY_MAX_QUERY_CHARS`), with a banner saying "Your query is N characters over the limit". `ask` refuses an oversize prompt before it opens the browser, and quotes the banner if the page shows one.
- **The composer** is a Lexical contenteditable. The driver pastes the prompt in chunks of at most 30,000 characters (`PERPLEXITY_PASTE_CHUNK`) without moving the caret, waits for the composer to settle, and reads the text back before sending.
- **Paste conversion:** the page turns a paste of about 40,000 characters or more into a `paste.txt` attachment. If any part of the paste becomes an attachment, the driver refuses to send. It never clicks "Paste as text", which truncates.
- **Order of checks:** a prompt is sent only after the model, Thinking, Search mode, the prompt text and every attachment have each been confirmed in the page, so a silently failed step never produces a mislabelled answer.

## Completion

- The driver polls every 10 seconds (`PERPLEXITY_POLL_MS`). An answer is finished when no Stop control shows and its text is unchanged across two polls while the answer's own **Copy row** (its action row with the Copy button) shows. Without a Copy row, the text must also stay unchanged for `PERPLEXITY_UNMARKED_SETTLE_MS` (default 60,000 ms), so a mid-stream pause is not taken as the end.
- Only a control named exactly "Stop", "Stop generating", "Stop response" or "Stop answering" counts as busy; earlier prompts echoed as buttons containing "stop" do not.
- If no answer text or Stop control appears within `PERPLEXITY_START_TIMEOUT_MS` (default 300,000 ms) after submitting, the run ends with exit 3 and `status: timeout`. A Thinking model in a long thread may still be working: capture it later.
- If the page closes after a finished answer was already seen, that answer is saved as normal (`status: ok`, `format: text`).

## Output

- **Format:** the driver copies the answer with its Copy button and saves that markdown, with citation links, when it agrees with the page text (`format: markdown`). Otherwise it saves the page text (`format: text`).
- **KaTeX:** answers with math usually fall back to text, because the page shows each formula twice while the copied markdown carries LaTeX. Text-format answers have no URLs and no list markers.
- **`clean.py`** strips KaTeX glyph lines (two characters or fewer) and bare citation-chip lines from a text-format answer. It keeps fenced code verbatim and drops only domain-like chip lines, lines ending `+N`, and runs of three or more one- or two-character lines that include a math operator. It is still a reading aid only: the chip lines it drops are the only source names a text answer has. Never take numbers or code from its output, and write it to a separate file (for example `<name>.clean.txt`), never over the raw answer.
- **Screenshots:** `<out>.before.png` (just before sending) and `<out>.after.png` (after the answer) show the 1400×1000 viewport only, not the whole answer. They show the signed-in account: never commit them.

## `capture`

- If `<out>.meta.json` exists with `answersBefore`, `capture` accepts only an answer block at index `answersBefore` or later and saves only that block, so it cannot return an earlier turn. Capture to the same `<out>` as the send for this reason.
- A finished answer is saved at once, on the first look. A running one is watched for up to `--wait-min` minutes (default 2); if it is still running then, `capture` writes `<out>.partial.md` with `status: timeout`. Keep the default and capture again later.
- `capture` prints `model: <label>`, read from the thread page's composer button, which a thread page sets to the model of its latest answer.
- `capture` never sends anything.

## Attachments

- `--attach` uploads each file and confirms that each one has its own chip. Perplexity truncates long names (for example `01 Source - Fact ...txt`), and the driver allows for that.
- Use attachments for sources, a PDF render of a deck (for layout), a plain-text export with speaker notes (for wording), and an artifact too large to paste.
- Give uploads numbered, role-labelled, versioned names, such as `01 Source - <title> v2.pdf` or `05 Under review - <artifact> v7.pdf`. Upload only files the user supplied or cited, plus your own exports or notes (labelled as notes).
- **Upload cap:** Perplexity has a weekly upload cap. If attachments fail, never upgrade or buy anything. Continue without them: point the model to files already uploaded in the thread, or describe the exact differences from the current version, and tell the user which reviews could not see the new file.

## Secret guard

`scripts/secret-scan.mjs` exports `findSecrets(text)`, which returns `[{type, line}]`, and `isSensitivePath(path)`, which returns a boolean. `ask` refuses (exit 1, `status: refused`, nothing sent) when the prompt contains a secret, or when an attachment is a sensitive path or contains a secret. `build_prompt.sh` refuses the same way. `--allow-sensitive` lets that one command through; `SKILL.md`'s "Secrets" says when it may be used. Reports name the finding type and line, never the value.

## Helpers

- **`build_prompt.sh <header> <draft-or-scope> <ledger> <out> [--preamble FILE] [--allow-sensitive]`** writes the preamble (if given), the header, then `=== ARTIFACT UNDER REVIEW ===` and the draft, then `=== DECISION LEDGER … ===` and the ledger. The header, draft and preamble must exist and not be blank; the ledger must exist but may be empty. Bad inputs, including a secret-guard refusal, exit 1 before the output is written, so never send after a failed build. It prints the character count, warns above 36,000 (90% of the limit) and fails above 40,000.
- **`verdicts.mjs <files…>`** prints one status per file. The verdict is the last non-empty line outside code fences: `VERDICT: NO FURTHER FEEDBACK` or `VERDICT: HAS FEEDBACK`, tolerant of `**`/`_` markup and case. A line naming both is MISSING. A review is INCONSISTENT when it says NO FURTHER FEEDBACK while a Critical, High or Medium section lists anything other than "None". Exit `0`: every review says NO FURTHER FEEDBACK. Exit `2`: any HAS FEEDBACK or MISSING, or no review to judge. Exit `3`: any INCONSISTENT, which takes precedence. Exit `64`: usage error. Pass the current version's files only: `review-vNN-r*-*.md`. Partial answers (`*.partial.md`) and `*.clean.md` files are skipped, so check separately that every round has its review file.
- **`clean.py <answer>`** prints the cleaned text (see "Output").

## Browser and install

- **Install:** `npm ci` in `scripts/` installs the pinned Playwright (never `npm install`, which can move it to a newer version). There is no fallback to a global Playwright: without the local one, the driver stops with "run npm ci in <scripts dir>". Locally, `./node_modules/.bin/playwright install chromium` in `scripts/` fetches the matching Chromium. In the cloud, the environment's setup script has done all of this.
- **Chromium search order:** when Playwright's own Chromium build is missing, as in a cloud image that ships an older one, the driver uses the newest `chromium-N` or `chromium_headless_shell-N` build it finds under, in order: `PLAYWRIGHT_BROWSERS_PATH`, the user's Playwright cache (`~/Library/Caches/ms-playwright` on macOS, `~/.cache/ms-playwright` elsewhere), and `/opt/pw-browsers`. Folders or binaries that are group- or world-writable are skipped, and a headed `login` uses only full `chromium-N` builds. `CHROME_PATH` is the last fallback. It prints `note: Playwright's own Chromium build is missing; using <path>`. That is fine; don't change the Playwright version to match.

## Environment variables

| Variable | Default | Effect |
|---|---|---|
| `PERPLEXITY_BASE_URL` | `https://www.perplexity.ai` | The site, and the origin that thread URLs must match |
| `PERPLEXITY_STORAGE_STATE_FILE`, `BROWSER_STORAGE_STATE_FILE` | | Session file paths ("Session") |
| `BROWSER_STORAGE_STATE`, `PERPLEXITY_STORAGE_STATE` | | Base64 session ("Session") |
| `PERPLEXITY_HEADED=1` | off | Show the browser window |
| `PERPLEXITY_HEADLESS=1` | off | Run `login` without a window (tests) |
| `PERPLEXITY_POLL_MS` | 10000 | Completion poll interval |
| `PERPLEXITY_UNMARKED_SETTLE_MS` | 60000 | How long text without a Copy row must stay unchanged |
| `PERPLEXITY_UI_TIMEOUT_MS` | 15000 | Wait for a UI element or for the page to take the prompt |
| `PERPLEXITY_START_TIMEOUT_MS` | 300000 | Wait for a submitted prompt's answer to start |
| `PERPLEXITY_LOGIN_TIMEOUT_MS` | 600000 | Wait for the user to sign in during `login` |
| `PERPLEXITY_PASTE_CHUNK` | 30000 | Characters per pasted chunk |
| `PERPLEXITY_MAX_QUERY_CHARS` | 40000 | Perplexity's per-query character limit |
| `PLAYWRIGHT_BROWSERS_PATH` | | First place searched for a Chromium build |
| `CHROME_PATH` | | Last-resort Chromium/Chrome binary |
| `PERPLEXITY_LOGIN_GRACE_MS` | 3000 | How long after load a late "Log in" control still counts as signed out |

## Manual fallback: driving the Perplexity UI by hand

Use this only if Playwright cannot run here and the user agrees. Use the built-in browser, and apply every rule in `SKILL.md`, including the lineup gate, one prompt at a time, and reading each answer in full.

- **Before every submit,** check that the composer label reads Search and "<Model> Thinking", because Perplexity can switch to Computer mode silently.
- **The composer** is a Lexical contenteditable with a 40,000-character limit. Paste chunks of at most 30,000 characters one after another, without moving the caret. Never click "Paste as text", which truncates to 40,000 characters. `execCommand('insertText')` drops every newline. Wait about 1 second before reading the text back, and check that there is exactly one copy of the prompt's unique first line. To clear the composer, select all and press Delete; Perplexity keeps a composer draft across reloads.
- **Completion:** "Researching…" means the answer is still running; "Researched … N sources" means it is done. Use the answer's Copy button to get markdown with citations.
- Close every tab you open when you are finished.
