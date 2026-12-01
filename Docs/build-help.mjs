// Builds the content of Relay's Help window (Relay/Resources/Help/relay-help.json) from the same MDX
// and meta.json files the docs site renders, so a page is written once in content/. It holds the
// sidebar's tree and every page as an HTML fragment, in one file because the app's resources are
// flattened into its bundle. See STYLE.md.
//
//   npm run build:help                    in Docs/
//
// The output depends only on the inputs, and it records their hash, which HelpLibraryTests recomputes
// to catch a page that was edited without rebuilding.
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join, posix, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import GithubSlugger from 'github-slugger';
import { toHtml } from 'hast-util-to-html';
import remarkGfm from 'remark-gfm';
import remarkMdx from 'remark-mdx';
import remarkParse from 'remark-parse';
import remarkRehype from 'remark-rehype';
import { createHighlighter } from 'shiki';
import { unified } from 'unified';

const root = dirname(fileURLToPath(import.meta.url));
const docsDir = join(root, 'content');
const outputFile = join(root, '../Relay/Resources/Help/relay-help.json');
const highlightLanguages = ['js', 'json', 'http', 'sh', 'graphql'];
const plainLanguages = new Set(['text', '']);

// MARK: Inputs

function filesUnder(dir) {
  return readdirSync(dir, { recursive: true })
    .map((name) => join(dir, name))
    .filter((path) => statSync(path).isFile())
    .filter((path) => !relative(root, path).split(sep).some((part) => part.startsWith('.')));
}

// HelpLibraryTests recomputes this, so a change to the algorithm belongs in both.
function hashInputs() {
  const paths = [...filesUnder(docsDir), join(root, 'build-help.mjs')]
    .map((path) => relative(root, path).split(sep).join('/'))
    .sort((a, b) => (Buffer.from(a) < Buffer.from(b) ? -1 : a === b ? 0 : 1));
  const hash = createHash('sha256');
  for (const path of paths) {
    hash.update(path);
    hash.update('\0');
    hash.update(readFileSync(join(root, path)));
    hash.update('\0');
  }
  return hash.digest('hex');
}

// MARK: Reading order

const errors = [];
const pagesBySource = new Map();

function report(page, node, message) {
  const line = node?.position?.start?.line;
  errors.push(`content/${page.source}${line ? `:${line}` : ''}: ${message}`);
}

function pageID(source) {
  const path = source.replace(/\.mdx$/, '').replace(/(^|\/)index$/, '');
  return path === '' ? 'index' : path.split('/').join('-');
}

// Walks meta.json the way the docs sidebar does: `---X---` starts a titled section, `...name` inlines
// a folder's pages and anything else is a page or a folder. A folder's index is the folder's own row.
// Returns the pages in reading order and the sidebar's sections.
function collectPages() {
  const pages = [];
  const listed = new Set();

  function walkFolder(folder) {
    const metaPath = join(docsDir, folder, 'meta.json');
    if (!existsSync(metaPath)) {
      errors.push(`content/${folder}: has no meta.json`);
      return { entries: [] };
    }
    const meta = JSON.parse(readFileSync(metaPath, 'utf8'));
    const result = { title: meta.title ?? folder, entries: [] };

    for (const entry of meta.pages ?? []) {
      const separator = /^---(.*)---$/.exec(entry);
      if (separator) {
        result.entries.push({ group: separator[1] });
        continue;
      }
      const isInlined = entry.startsWith('...');
      const name = entry.replace(/^\.\.\./, '');
      const path = posix.join(folder, name);
      if (existsSync(join(docsDir, path, 'meta.json'))) {
        const child = walkFolder(path);
        if (isInlined) {
          result.entries.push(...child.entries);
        } else if (child.page) {
          result.entries.push({ title: child.title, page: child.page, children: child.entries });
        } else {
          errors.push(`content/${path}: needs an index.mdx to have a row in the sidebar`);
        }
      } else if (existsSync(join(docsDir, `${path}.mdx`))) {
        const source = `${path}.mdx`;
        listed.add(source);
        const page = { source, id: pageID(source) };
        pages.push(page);
        if (name === 'index' && folder !== '') result.page = page;
        else result.entries.push({ page });
      } else {
        errors.push(`content/${folder ? `${folder}/` : ''}meta.json: "${entry}" isn't a page or a folder`);
      }
    }
    return result;
  }

  const entries = walkFolder('').entries;
  for (const path of filesUnder(docsDir)) {
    const source = relative(docsDir, path).split(sep).join('/');
    if (source.endsWith('.mdx') && !listed.has(source)) {
      errors.push(`content/${source}: isn't listed in its folder's meta.json`);
    }
  }

  const ids = new Set();
  for (const page of pages) {
    if (ids.has(page.id)) errors.push(`content/${page.source}: page id ${page.id} is already used`);
    ids.add(page.id);
  }
  return { pages, entries };
}

// MARK: Parsing

const parser = unified().use(remarkParse).use(remarkMdx).use(remarkGfm);

function textOf(node) {
  if (typeof node.value === 'string') return node.value;
  return (node.children ?? []).map(textOf).join('');
}

function visit(node, callback) {
  callback(node);
  for (const child of node.children ?? []) visit(child, callback);
}

function parsePage(page) {
  const raw = readFileSync(join(docsDir, page.source), 'utf8');
  const match = /^---\n([\s\S]*?)\n---\n/.exec(raw);
  const fields = {};
  if (match) {
    for (const line of match[1].split('\n')) {
      const colon = line.indexOf(':');
      if (colon > 0) fields[line.slice(0, colon).trim()] = line.slice(colon + 1).trim();
    }
  }
  if (!fields.title) report(page, null, 'frontmatter has no title');
  if (!fields.description) report(page, null, 'frontmatter has no description');
  page.title = fields.title ?? '';
  page.description = fields.description ?? '';

  // Blank lines keep the parser's line numbers matching the file.
  const body = match ? '\n'.repeat(match[0].split('\n').length - 1) + raw.slice(match[0].length) : raw;
  try {
    page.tree = parser.parse(body);
  } catch (error) {
    errors.push(`content/${page.source}:${error.line ?? '?'}: ${error.reason ?? error.message}`);
    page.tree = { type: 'root', children: [] };
  }

  // A JSX element alone on a line that holds its text on the same line parses as a paragraph
  // around a text element; MDX's compiler unravels these, and remark-mdx alone doesn't.
  visit(page.tree, (node) => {
    if (!node.children) return;
    node.children = node.children.map((child) => {
      const content = child.type === 'paragraph'
        ? child.children.filter((inner) => inner.type !== 'text' || inner.value.trim() !== '')
        : [];
      return content.length === 1 && content[0].type === 'mdxJsxTextElement' && content[0].name !== 'Kbd'
        ? { ...content[0], type: 'mdxJsxFlowElement' }
        : child;
    });
  });

  // The site uses github-slugger the same way, so #hash links mean the same in both.
  const slugger = new GithubSlugger();
  page.anchors = new Set();
  visit(page.tree, (node) => {
    if (node.type !== 'heading') return;
    const slug = slugger.slug(textOf(node));
    page.anchors.add(slug);
    node.data = { ...node.data, hProperties: { ...node.data?.hProperties, id: slug } };
  });
}

// MARK: Links

// Resolves a link the way the site does: a page's file, then a folder's index, relative to the
// linking file. Returns the window's href, or undefined after reporting one that doesn't resolve.
function resolveHref(page, node, url) {
  const [path, hash] = url.split('#', 2);

  if (path === '') {
    if (page.anchors.has(hash)) return url;
    report(page, node, `link ${url} doesn't match a heading on this page`);
    return undefined;
  }
  if (/^(https?:|mailto:)/.test(path)) return url;
  if (!path.startsWith('./') && !path.startsWith('../')) {
    report(page, node, `link ${url} should be a relative path or a full URL`);
    return undefined;
  }

  const base = posix.normalize(posix.join(posix.dirname(page.source), path));
  const target = [base, `${base}.mdx`, posix.join(base, 'index.mdx')]
    .map((candidate) => pagesBySource.get(candidate))
    .find(Boolean);
  if (!target) {
    report(page, node, `link ${url} doesn't match a page`);
    return undefined;
  }
  if (hash && !target.anchors.has(hash)) {
    report(page, node, `link ${url} doesn't match a heading on ${target.source}`);
    return undefined;
  }
  return `${target.id}${hash ? `#${hash}` : ''}`;
}

function resolveLinks(page) {
  visit(page.tree, (node) => {
    if (node.type !== 'link') return;
    node.url = resolveHref(page, node, node.url) ?? node.url;
  });
}

// MARK: Components

function element(tagName, className, children, properties = {}) {
  return { type: 'element', tagName, properties: { ...(className ? { className: [className] } : {}), ...properties }, children };
}

function text(value) {
  return { type: 'text', value };
}

function attribute(node, name) {
  return node.attributes.find((item) => item.name === name)?.value;
}

function evaluate(page, node, expression) {
  switch (expression?.type) {
    case 'Literal':
      return expression.value;
    case 'TemplateLiteral':
      if (expression.expressions.length === 0) return expression.quasis[0].value.cooked;
      break;
    case 'ArrayExpression':
      return expression.elements.map((item) => evaluate(page, node, item));
    case 'ObjectExpression':
      return Object.fromEntries(expression.properties.map((property) => [
        property.key.name ?? property.key.value,
        evaluate(page, node, property.value),
      ]));
  }
  report(page, node, `<${node.name}> has a value this script can't read (${expression?.type})`);
  return undefined;
}

const isPhrasing = (node) => !['paragraph', 'list', 'code', 'table', 'heading', 'blockquote'].includes(node.type)
  && node.type !== 'mdxJsxFlowElement';

function renderCallout(page, node, state) {
  const title = attribute(node, 'title');
  const type = attribute(node, 'type');
  const kind = type === 'warn' ? 'important' : (title ?? 'note').toLowerCase();
  if (!title) report(page, node, '<Callout> has no title');
  if (!['note', 'tip', 'important'].includes(kind)) report(page, node, `<Callout> kind "${kind}" isn't supported`);

  const content = state.all(node);
  const body = node.children.every(isPhrasing) ? [element('p', '', content)] : content;
  return element('aside', `callout callout-${kind}`, [element('p', 'callout-title', [text(title ?? '')]), ...body]);
}

function renderTypeTable(page, node) {
  const fields = evaluate(page, node, attribute(node, 'type')?.data?.estree?.body?.[0]?.expression) ?? {};
  const rows = Object.entries(fields).map(([name, field]) => {
    for (const key of Object.keys(field)) {
      if (!['type', 'typeDescription', 'typeDescriptionLink', 'required', 'description', 'default'].includes(key)) {
        report(page, node, `<TypeTable> field "${name}" has "${key}", which this script doesn't show`);
      }
    }
    const description = [];
    if (field.description) description.push(text(field.description));
    if (field.typeDescription) description.push(element('p', 'type-default', [text(field.typeDescription)]));
    if (field.default !== undefined) {
      description.push(element('p', 'type-default', [text('Default: '), element('code', '', [text(String(field.default))])]));
    }
    const typeCode = element('code', '', [text(field.type ?? '')]);
    const typeHref = field.typeDescriptionLink && resolveHref(page, node, field.typeDescriptionLink);
    const nameCell = [element('code', '', [text(name)])];
    if (field.required) nameCell.push(element('span', 'type-required', [text('Required')]));
    return element('tr', '', [
      element('td', 'type-name', nameCell),
      element('td', 'type-type', [typeHref ? element('a', '', [typeCode], { href: typeHref }) : typeCode]),
      element('td', '', description),
    ]);
  });
  const head = ['Name', 'Type', 'Description'].map((title) => element('th', '', [text(title)]));
  return element('table', 'type-table', [element('thead', '', [element('tr', '', head)]), element('tbody', '', rows)]);
}

function renderComponent(page, node, state) {
  switch (node.name) {
    case 'Callout':
      return renderCallout(page, node, state);
    case 'Kbd':
      return element('kbd', '', state.all(node));
    case 'TypeTable':
      return renderTypeTable(page, node);
    case 'Tabs':
      // One after another instead of tabs, so search finds every tab's content and pages need no
      // JavaScript.
      return element('div', 'tabs', state.all(node));
    case 'Tab':
      return element('div', 'tab', [element('h3', 'tab-label', [text(attribute(node, 'value') ?? '')]), ...state.all(node)]);
    default:
      report(page, node, `<${node.name}> isn't supported in help; add it to renderComponent in build-help.mjs`);
      return undefined;
  }
}

function renderPageTree(page, highlighter) {
  const component = (state, node) => renderComponent(page, node, state);
  const unsupported = (state, node) => {
    report(page, node, `${node.type} isn't supported in help: ${node.value ?? ''}`.trim());
    return undefined;
  };
  const processor = unified().use(remarkRehype, {
    handlers: {
      mdxJsxFlowElement: component,
      mdxJsxTextElement: component,
      mdxFlowExpression: unsupported,
      mdxTextExpression: unsupported,
      mdxjsEsm: unsupported,
      html: unsupported,
      code(state, node) {
        const lang = node.lang ?? '';
        if (plainLanguages.has(lang)) {
          return element('pre', 'shiki', [element('code', '', [text(node.value)])]);
        }
        if (!highlightLanguages.includes(lang)) {
          report(page, node, `code language "${lang}" isn't loaded; add it to highlightLanguages in build-help.mjs`);
          return element('pre', 'shiki', [element('code', '', [text(node.value)])]);
        }
        const root = highlighter.codeToHast(node.value, {
          lang,
          themes: { light: 'github-light', dark: 'github-dark' },
          defaultColor: false,
        });
        return root.children[0];
      },
    },
  });
  return processor.runSync(page.tree);
}

// MARK: Output

function escapeHTML(value) {
  return value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
}

function plainText(node) {
  return textOf(node).replace(/\s+/g, ' ').trim();
}

function renderPage(page, highlighter) {
  const tree = renderPageTree(page, highlighter);
  const headings = [];
  visit(tree, (node) => {
    if (/^h[2-4]$/.test(node.tagName ?? '')) headings.push(plainText(node));
  });
  return {
    id: page.id,
    title: page.title,
    description: page.description,
    headings,
    text: plainText(tree),
    html: `<h1>${escapeHTML(page.title)}</h1>\n<p class="abstract">${escapeHTML(page.description)}</p>\n${toHtml(tree)}`,
  };
}

function sidebarItems(entries) {
  return entries.map((entry) => {
    const item = { title: entry.title ?? entry.page.title, page: entry.page.id };
    if (entry.children) item.children = sidebarItems(entry.children);
    return item;
  });
}

// Each separator starts a section; pages before the first one are in an untitled section.
function sidebarSections(entries) {
  const sections = [{ items: [] }];
  for (const entry of entries) {
    if (entry.group) sections.push({ title: entry.group, items: [] });
    else sections.at(-1).items.push(entry);
  }
  return sections
    .filter((section) => section.items.length > 0)
    .map((section) => ({ ...section, items: sidebarItems(section.items) }));
}

async function main() {
  const { pages, entries } = collectPages();
  pages.forEach(parsePage);
  for (const page of pages) pagesBySource.set(page.source, page);
  pages.forEach(resolveLinks);

  const highlighter = await createHighlighter({ themes: ['github-light', 'github-dark'], langs: highlightLanguages });
  const library = {
    sourceHash: hashInputs(),
    sections: sidebarSections(entries),
    pages: pages.map((page) => renderPage(page, highlighter)),
  };
  highlighter.dispose();

  if (errors.length > 0) {
    console.error(`build-help: ${errors.length} problem${errors.length === 1 ? '' : 's'}:\n${errors.map((error) => `  ${error}`).join('\n')}`);
    process.exitCode = 1;
    return;
  }

  const output = `${JSON.stringify(library, null, 1)}\n`;
  if (existsSync(outputFile) && readFileSync(outputFile, 'utf8') === output) {
    console.log('build-help: Relay/Resources/Help/relay-help.json is up to date.');
    return;
  }
  mkdirSync(dirname(outputFile), { recursive: true });
  writeFileSync(outputFile, output);
  console.log(`build-help: wrote ${pages.length} pages to Relay/Resources/Help/relay-help.json.`);
}

await main();
