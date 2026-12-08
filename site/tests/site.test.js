import { doctorSuite, unitSuite } from 'alo-design/site/unit';

const siteDir = `${import.meta.dirname}/..`;
unitSuite({ siteDir });
doctorSuite({ siteDir });
