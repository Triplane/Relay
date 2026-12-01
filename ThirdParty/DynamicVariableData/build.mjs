// Extracts the English word lists and tables behind Postman's dynamic variables
// ({{$randomFirstName}} and the rest) into one JSON resource for Relay's Swift
// generators, writes the license file that goes with it and refreshes the
// built-files table in VENDOR.md. Run through ./build.sh.
//
// Postman generates these values with @faker-js/faker 5.5.3 (English) through
// postman-collection's lib/superstring/dynamic-variables.js. Relay ports the
// generators to Swift (Relay/Services/DynamicVariables/) and reads only data
// from here, so the output holds lists, never code.

import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const outDir = join(here, '..', '..', 'Relay', 'Resources', 'DynamicVariables');
const dataFile = 'relay-dynamic-data-en.json';
const licenseFile = 'relay-dynamic-data-licenses.txt';

const fakerDir = join(here, 'node_modules', '@faker-js', 'faker');
const postmanDir = join(here, 'node_modules', 'postman-collection');
const packageJSON = (dir) => JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'));
const fakerVersion = packageJSON(fakerDir).version;
const postmanVersion = packageJSON(postmanDir).version;

// The faker instance Postman uses.
const faker = require('@faker-js/faker/locale/en');
const definitions = faker.definitions;
const iban = require('@faker-js/faker/lib/iban');
const postmanVariables = require('postman-collection/lib/superstring/dynamic-variables');

// A module-private array constant, read from its source: `name = [ ... ]`.
function arrayConstant(file, name) {
  const source = readFileSync(file, 'utf8');
  const match = source.match(new RegExp(`\\b${name}\\s*=\\s*(\\[[\\s\\S]*?\\])`));
  if (!match) throw new Error(`${relative(here, file)}: no ${name} array`);
  const value = new Function(`return ${match[1]};`)();
  if (!Array.isArray(value) || value.some((item) => typeof item !== 'string')) {
    throw new Error(`${relative(here, file)}: ${name} isn't an array of strings`);
  }
  return value;
}

// The leading /* … */ comment of a file, without the comment markers.
function leadingComment(file) {
  const match = readFileSync(file, 'utf8').match(/^\s*\/\*([\s\S]*?)\*\//);
  if (!match) throw new Error(`${relative(here, file)}: no leading comment`);
  return match[1].trim();
}

function strings(value, path) {
  if (!Array.isArray(value) || value.length === 0 || value.some((item) => typeof item !== 'string')) {
    throw new Error(`faker definitions: ${path} isn't a non-empty array of strings`);
  }
  return value;
}

const unique = (values) => [...new Set(values)];

const postmanSource = join(postmanDir, 'lib', 'superstring', 'dynamic-variables.js');
const systemSource = join(fakerDir, 'lib', 'system.js');

// faker's system.fileType/fileExt pick from every type and extension in the
// MIME table, each once, in table order; commonFileExt picks from the
// extensions of one of a few common MIME types.
const mimeTypes = definitions.system.mimeTypes;
const mimeTypeNames = Object.keys(mimeTypes);
const commonMimeTypes = arrayConstant(systemSource, 'commonMimeTypes');
const commonExtensions = {};
for (const type of commonMimeTypes) {
  commonExtensions[type] = strings(mimeTypes[type]?.extensions, `system.mimeTypes['${type}'].extensions`);
}

const data = {
  source: {
    faker: fakerVersion,
    postmanCollection: postmanVersion,
  },
  postman: {
    // Every dynamic variable Postman defines, as tokens name them (`$guid`).
    variables: Object.keys(postmanVariables),
    locales: arrayConstant(postmanSource, 'LOCALES'),
    directoryPaths: arrayConstant(postmanSource, 'DIRECTORY_PATHS'),
  },
  name: {
    firstName: strings(definitions.name.first_name, 'name.first_name'),
    maleFirstName: strings(definitions.name.male_first_name, 'name.male_first_name'),
    femaleFirstName: strings(definitions.name.female_first_name, 'name.female_first_name'),
    lastName: strings(definitions.name.last_name, 'name.last_name'),
    prefix: strings(definitions.name.prefix, 'name.prefix'),
    suffix: strings(definitions.name.suffix, 'name.suffix'),
    jobDescriptor: strings(definitions.name.title.descriptor, 'name.title.descriptor'),
    jobArea: strings(definitions.name.title.level, 'name.title.level'),
    jobType: strings(definitions.name.title.job, 'name.title.job'),
  },
  address: {
    cityPrefix: strings(definitions.address.city_prefix, 'address.city_prefix'),
    citySuffix: strings(definitions.address.city_suffix, 'address.city_suffix'),
    cityName: strings(definitions.address.city_name, 'address.city_name'),
    streetSuffix: strings(definitions.address.street_suffix, 'address.street_suffix'),
    county: strings(definitions.address.county, 'address.county'),
    country: strings(definitions.address.country, 'address.country'),
    countryCode: strings(definitions.address.country_code, 'address.country_code'),
    state: strings(definitions.address.state, 'address.state'),
  },
  phone: {
    // phoneNumberFormat(0), the only format Postman uses.
    format: strings(definitions.phone_number.formats, 'phone_number.formats')[0],
  },
  company: {
    suffix: strings(definitions.company.suffix, 'company.suffix'),
    adjective: strings(definitions.company.adjective, 'company.adjective'),
    descriptor: strings(definitions.company.descriptor, 'company.descriptor'),
    noun: strings(definitions.company.noun, 'company.noun'),
    bsVerb: strings(definitions.company.bs_verb, 'company.bs_verb'),
    bsAdjective: strings(definitions.company.bs_adjective, 'company.bs_adjective'),
    bsNoun: strings(definitions.company.bs_noun, 'company.bs_noun'),
  },
  commerce: {
    color: strings(definitions.commerce.color, 'commerce.color'),
    department: strings(definitions.commerce.department, 'commerce.department'),
    productAdjective: strings(definitions.commerce.product_name.adjective, 'commerce.product_name.adjective'),
    productMaterial: strings(definitions.commerce.product_name.material, 'commerce.product_name.material'),
    product: strings(definitions.commerce.product_name.product, 'commerce.product_name.product'),
  },
  database: {
    column: strings(definitions.database.column, 'database.column'),
    type: strings(definitions.database.type, 'database.type'),
    collation: strings(definitions.database.collation, 'database.collation'),
    engine: strings(definitions.database.engine, 'database.engine'),
  },
  date: {
    month: strings(definitions.date.month.wide, 'date.month.wide'),
    weekday: strings(definitions.date.weekday.wide, 'date.weekday.wide'),
  },
  finance: {
    accountType: strings(definitions.finance.account_type, 'finance.account_type'),
    transactionType: strings(definitions.finance.transaction_type, 'finance.transaction_type'),
    // In table order; a symbol may be empty.
    currencies: Object.entries(definitions.finance.currency).map(([name, currency]) => ({
      name,
      code: currency.code,
      symbol: currency.symbol,
    })),
  },
  hacker: {
    abbreviation: strings(definitions.hacker.abbreviation, 'hacker.abbreviation'),
    adjective: strings(definitions.hacker.adjective, 'hacker.adjective'),
    noun: strings(definitions.hacker.noun, 'hacker.noun'),
    verb: strings(definitions.hacker.verb, 'hacker.verb'),
    ingverb: strings(definitions.hacker.ingverb, 'hacker.ingverb'),
    phrase: strings(definitions.hacker.phrase, 'hacker.phrase'),
  },
  internet: {
    freeEmail: strings(definitions.internet.free_email, 'internet.free_email'),
    exampleEmail: strings(definitions.internet.example_email, 'internet.example_email'),
    domainSuffix: strings(definitions.internet.domain_suffix, 'internet.domain_suffix'),
  },
  lorem: {
    words: strings(definitions.lorem.words, 'lorem.words'),
  },
  system: {
    mimeTypes: mimeTypeNames,
    fileTypes: unique(mimeTypeNames.map((name) => name.split('/')[0])),
    fileExtensions: unique(mimeTypeNames.flatMap((name) => mimeTypes[name].extensions ?? [])),
    commonFileTypes: arrayConstant(systemSource, 'commonFileTypes'),
    commonMimeTypes,
    commonExtensions,
  },
  iban: {
    formats: iban.formats.map((format) => ({
      country: format.country,
      bban: format.bban.map((part) => ({ type: part.type, count: part.count })),
    })),
    alpha: strings(iban.alpha, 'iban.alpha'),
    pattern10: strings(iban.pattern10, 'iban.pattern10'),
    pattern100: strings(iban.pattern100, 'iban.pattern100'),
    iso3166: strings(iban.iso3166, 'iban.iso3166'),
  },
};

if (data.postman.variables.length !== 118) {
  throw new Error(`postman-collection ${postmanVersion} defines ${data.postman.variables.length} dynamic variables, not 118; update Relay's catalog`);
}

mkdirSync(outDir, { recursive: true });
const output = JSON.stringify(data, null, 1) + '\n';
writeFileSync(join(outDir, dataFile), output);

const rule = '='.repeat(78);
const license = (title, text) => `\n${rule}\n${title}\n${rule}\n\n${text.trim()}\n`;
const licenses =
  'Third-party data and algorithms behind Relay\'s dynamic variables\n' +
  `(Relay/Resources/DynamicVariables/${dataFile} and\n` +
  'Relay/Services/DynamicVariables/, which ports faker\'s generators to Swift).\n\n' +
  'Generated by ThirdParty/DynamicVariableData/build.sh. Do not edit by hand.\n' +
  license(`@faker-js/faker ${fakerVersion} (MIT)`, readFileSync(join(fakerDir, 'MIT-LICENSE.txt'), 'utf8')) +
  license(
    `mime-db 1.21.0 (MIT), as bundled in @faker-js/faker ${fakerVersion} (lib/locales/en/system/mimeTypes.js)`,
    leadingComment(join(fakerDir, 'lib', 'locales', 'en', 'system', 'mimeTypes.js')),
  ) +
  license(
    `User agent generator, as bundled in @faker-js/faker ${fakerVersion} (vendor/user-agent.js)`,
    leadingComment(join(fakerDir, 'vendor', 'user-agent.js')),
  ) +
  license(
    `postman-collection ${postmanVersion} (Apache-2.0): the variable list, LOCALES and DIRECTORY_PATHS\n` +
      'from lib/superstring/dynamic-variables.js',
    readFileSync(join(postmanDir, 'LICENSE.md'), 'utf8'),
  );
writeFileSync(join(outDir, licenseFile), licenses);

// Refresh the generated table in VENDOR.md.
const sha256 = createHash('sha256').update(output).digest('hex');
const vendorPath = join(here, 'VENDOR.md');
const begin = '<!-- BEGIN GENERATED: built files -->';
const end = '<!-- END GENERATED: built files -->';
const table = [
  '| Built file | Sources | Size (bytes) | SHA-256 |',
  '| --- | --- | ---: | --- |',
  `| \`${dataFile}\` | @faker-js/faker ${fakerVersion}, postman-collection ${postmanVersion} | ${Buffer.byteLength(output)} | \`${sha256}\` |`,
].join('\n');
if (existsSync(vendorPath)) {
  const vendor = readFileSync(vendorPath, 'utf8');
  const start = vendor.indexOf(begin);
  const stop = vendor.indexOf(end);
  if (start === -1 || stop === -1) throw new Error('VENDOR.md is missing the generated-table markers');
  writeFileSync(vendorPath, vendor.slice(0, start + begin.length) + '\n' + table + '\n' + vendor.slice(stop));
}

console.log(`${dataFile} ${Buffer.byteLength(output)} bytes  ${sha256}`);
console.log(`${data.postman.variables.length} Postman dynamic variables`);
console.log(`Output: ${relative(process.cwd(), outDir) || '.'}`);
