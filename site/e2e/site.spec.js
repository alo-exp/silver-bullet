import { expect, test } from '@playwright/test';
import { e2eSuite } from 'alo-design/site/e2e';
e2eSuite({ test, expect, siteDir: `${import.meta.dirname}/..` });
