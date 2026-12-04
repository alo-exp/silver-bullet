#!/usr/bin/env node
import fs from 'node:fs';
import { reviewStatus } from './verdict-parse.mjs';

const EXIT = { 'NO FURTHER FEEDBACK': 0, 'HAS FEEDBACK': 2, MISSING: 2, INCONSISTENT: 3 };
const isSkipped = (file) => /\.(?:partial|clean)\.md$/i.test(file);

function statusOf(file) {
  try {
    if (fs.statSync(file).isDirectory()) {
      console.error(`verdicts: ${file} is a directory, not a review file`);
      return 'MISSING';
    }
    return reviewStatus(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    console.error(`verdicts: cannot read ${file}: ${err.code ?? err.message}`);
    return 'MISSING';
  }
}

const files = process.argv.slice(2);
if (files.length === 0) {
  console.error('usage: node verdicts.mjs <review files...>');
  process.exitCode = 64;
} else {
  let worst = 0;
  let judged = 0;
  for (const file of files) {
    if (isSkipped(file)) {
      console.log(`${file}\tSKIPPED`);
      continue;
    }
    judged += 1;
    const status = statusOf(file);
    console.log(`${file}\t${status}`);
    worst = Math.max(worst, EXIT[status]);
  }
  if (judged === 0) {
    console.error('verdicts: no review files to judge (every argument was skipped)');
    worst = 2;
  }
  process.exitCode = worst;
}
