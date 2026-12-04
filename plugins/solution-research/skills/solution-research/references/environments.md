# Environments and lanes

Run the capability probe in Step 0 and pick a lane. The lane sets which tools exist, which modes are allowed, and how questions are asked. Record the lane and the capabilities found in `run-config.json` (`run.lane`) and in the preregistration.

## Capability probe
Check each item. Do not assume.
1. Can I run Python 3.9 or newer (`python3 --version`)? Can I run `sr.py`?
2. Can I spawn subagents (a subagent or agent tool, or custom agents)?
3. Is there a question tool (a tool that shows the user a question with options)?
4. Is there a built-in browser?
5. Can I fetch pages (a fetch tool, curl)? Can I search the web?
6. Are `gh` and `hpr` (hyperresearch) on the path? Is the deep-research skill installed? Is the perplexity skill installed?
7. Can I write files that persist across the conversation?
Pick the lane from the answers below. If the answers fit none, use the lane with the fewest capabilities that matches, and say what is missing.

## Lane A: Claude Code (everything)
- Subagents, shell, Python, `gh`, the built-in browser, the question tool, hyperresearch, deep-research and perplexity (if installed).
- All three modes.
- Questions: use the question tool, two rounds of at most four questions.
- Browser-only pages: the built-in browser, in your own tab, closed afterwards. Use no other browser unless the user asks.
- Subagents: render with `sr.py brief`, one output file per agent, validate with `sr.py validate`. Use the host's routing policy for model and effort.
- Resolve the skill directory from the loaded skill's path. Scripts are at `scripts/sr.py` under it.

## Lane B: Codex
- Subagents are Codex custom agents. Shell and Python work. Hyperresearch is invoked as `$hyperresearch`.
- No built-in browser: browser-only pages are `unverified` or deferred, or listed for the user to fetch. Do not guess their content.
- No question tool: ask numbered questions in one message, and stop. Resume from the user's answers. Write answers into the preregistration as they come.
- All three modes are possible if custom agents are configured. If they are not, run Standard with sequential passes and the caveat, as in lane C.
- Skill location: the skill is copied into the Codex skills folder. Run `sr.py` from there.

## Lane C: Claude.ai
- No subagents and no CLIs. Code execution, web search and fetch are available. Network access from code may be limited. Treat `sr.py` as an offline tool that works on saved text.
- Standard mode at most. Quick is fine.
- Passes run in sequence in one conversation: discover, then rate, then verify with a deliberate fresh start ("review as if you had not seen this rating"). State the caveat in the report: the reviews are not independent, so correlated errors are more likely. Lower the stated confidence one level.
- Quote check: `sr.py quotes --offline` against the saved page text. Save text for every quoted page into the sandbox files. If a page cannot be saved, the cell is `unverified`.
- Rigorous request: refuse politely, say why (no independent agents), and offer to emit `run-config.json`, `preregistration.md`, the checklist and the rendered briefs (`sr.py brief`) as files the user can take to Claude Code.
- Questions: no question tool, so ask numbered questions in one message, and stop for the answer.
- Offer the user a download of the run folder at the end (the code execution file output).

## Lane D: ChatGPT
- ChatGPT accepts SKILL.md uploads on business, enterprise and education plans. Treat it as lane C: same limits, same caveats, same refusal of Rigorous.
- If the user has no code execution, run in "by hand" form: use the stage files as a checklist, and apply the rules in `rubric.md` and `security-and-evidence.md`. Say which gates could not run.

## What changes by lane
| | A | B | C and D |
|---|---|---|---|
| Subagents | yes | custom agents | no, sequential passes |
| Browser-only pages | built-in browser | defer or unverified | defer or unverified |
| Question tool | yes | no, numbered questions | no, numbered questions |
| Max mode | Rigorous | Rigorous (with agents) | Standard |
| Quote check | live or offline | live or offline | offline |
| Hyperresearch | full run or primitives | `$hyperresearch` | not available |
| Independence | real | real with agents | not independent |

## When the lane is missing something
Say so in one line, name the substitute, and note the effect on confidence in the preregistration. Never fall back silently.
