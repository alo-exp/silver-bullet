
const NFF = 'NO FURTHER FEEDBACK';
const HAS = 'HAS FEEDBACK';

const FENCE = /^ {0,3}(`{3,}|~{3,})(.*)$/;

// Each line of the text with a flag saying whether it is part of a fenced code block (fence lines included). An
// unclosed fence runs to the end of the text, as in CommonMark.
function linesWithFences(text) {
  const out = [];
  let fence = null;
  for (const line of (typeof text === 'string' ? text : '').split(/\r?\n/)) {
    const m = FENCE.exec(line);
    if (fence) {
      if (m && m[1][0] === fence.char && m[1].length >= fence.len && m[2].trim() === '') fence = null;
      out.push({ line, fenced: true });
    } else if (m && !(m[1][0] === '`' && m[2].includes('`'))) {
      fence = { char: m[1][0], len: m[1].length };
      out.push({ line, fenced: true });
    } else {
      out.push({ line, fenced: false });
    }
  }
  return out;
}

// Removes emphasis and inline-code markers and zero-width characters, and collapses whitespace.
function plain(line) {
  return line.replace(/[​-‍﻿]/g, '').replace(/[*_`]/g, '').replace(/\s+/g, ' ').trim();
}

const VERDICT = /^VERDICT ?: ?(NO FURTHER FEEDBACK|HAS FEEDBACK)(?![A-Za-z])/i;

export function extractVerdict(text) {
  const last = linesWithFences(text).filter(({ line, fenced }) => !fenced && line.trim() !== '').at(-1);
  if (!last) return null;
  const s = plain(last.line).toUpperCase();
  if (s.includes(NFF) && s.includes(HAS)) return null;
  const m = VERDICT.exec(s);
  return m ? m[1] : null;
}


const MATERIAL = new Set(['critical', 'high', 'medium']);
const SEVERITY_LABEL = /^(critical|high|medium|low)(?: (?:severity|priority|findings?|issues?))?(?: ?\(\d+\))?(?:(?: ?[:：]| [—–-] )(.*))?$/i;
const NONE = /^(?:none(?! of\b)\b.*|n\/?a\.?|nothing\b.*|(?:there (?:are|were|is) |i (?:found|see|have) )?no (?:[\w-]+ ){0,3}(?:findings?|issues?|items?|concerns?|problems?|errors?|defects?)\b.*)$/i;
const HEADING = /^#{1,6}\s/;
const BOLD_LINE = /^(?:\*\*|__)[^*_].*(?:\*\*|__):?$/;
const RULE = /^(?:-{3,}|\*{3,}|_{3,})$/;

function unmark(s) {
  return s.replace(/^(?:#{1,6} |> ?|[-+•] |\d+[.)] )+/, '').trim();
}

function isItem(s) {
  return s !== '' && !NONE.test(s) && !VERDICT.test(s);
}

function tableSeverityRow(trimmed) {
  if (!trimmed.startsWith('|')) return null;
  const cells = trimmed.replace(/^\||\|$/g, '').split('|').map((c) => plain(c));
  const severity = cells[0]?.toLowerCase();
  if (!['critical', 'high', 'medium', 'low'].includes(severity)) return null;
  return { severity, items: cells.slice(1).filter((c) => c !== '-' && isItem(c)) };
}

export function hasMaterialFindings(text) {
  let section = null;
  for (const { line, fenced } of linesWithFences(text)) {
    const trimmed = line.trim();
    if (trimmed === '') continue;
    if (fenced) {
      if (MATERIAL.has(section)) return true;
      continue;
    }
    const row = tableSeverityRow(trimmed);
    if (row) {
      if (MATERIAL.has(row.severity) && row.items.length > 0) return true;
      continue;
    }
    const s = unmark(plain(trimmed));
    const label = SEVERITY_LABEL.exec(s);
    if (label) {
      section = label[1].toLowerCase();
      const inline = (label[2] ?? '').trim();
      if (MATERIAL.has(section) && isItem(unmark(inline))) return true;
      continue;
    }
    if (HEADING.test(trimmed) || BOLD_LINE.test(trimmed) || RULE.test(trimmed.replace(/ /g, ''))) {
      section = null;
      continue;
    }
    if (MATERIAL.has(section) && isItem(s)) return true;
  }
  return false;
}

export function reviewStatus(text) {
  const verdict = extractVerdict(text);
  if (verdict === null) return 'MISSING';
  if (verdict === NFF && hasMaterialFindings(text)) return 'INCONSISTENT';
  return verdict;
}
