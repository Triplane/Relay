# Relay docs style

The docs in `content/` follow the voice and structure of Apple Developer documentation (developer.apple.com). Every page is MDX rendered by Fumadocs. Read this before writing or editing a page.

## Page kinds

There are three kinds of page, and each has a fixed shape.

### Collection pages

Each section folder has an `index.mdx` that introduces the section and lists its pages, like a framework landing page.

```mdx
---
title: Requests
description: Build HTTP requests with any method, headers, body and settings.
---

## Overview

One to three short paragraphs: what this area of Relay is for and the ideas the pages share.

## Topics

### Essentials

- [Creating and managing requests](./creating-and-managing-requests): Keep requests as drafts or save them in collections.
- [Setting the method and URL](./setting-the-method-and-url): Choose an HTTP method and build the URL and its query parameters.

### Bodies

- [Adding a request body](./adding-a-request-body): Send text, JSON, form fields or files with a request.
```

Each Topics link is followed by a colon and that page's abstract, verbatim.

### Articles

Articles explain a task or a concept. Titles are gerund phrases in sentence case: "Sending your first request", "Organizing requests into collections", "Authorizing requests with OAuth 2.0".

```mdx
---
title: Managing environments
description: Switch between sets of variables for development, staging and production.
---

## Overview

What the feature is, when you'd use it and how it relates to the rest of Relay. Two or three paragraphs at most.

## Create an environment

Prose, then numbered steps where the UI needs them:

1. In the sidebar, click the workspace menu and choose Edit Workspaces….
2. Click Variables.
3. Click the Add button (+) at the bottom of the window.

## Switch environments

…

## See Also

- [Using variables](../variables/using-variables): Insert values into requests with `{{name}}` tokens.
- [Keeping secrets on your Mac](./keeping-secrets-on-your-mac): Keep tokens and passwords out of shared workspace files.
```

- The H2 sections after Overview are imperative and in sentence case: "Create an environment", "Send a token in a query parameter".
- Use H3 for subsections. Don't go deeper.
- End with `## See Also`: two to five related pages, each followed by a colon and its abstract.

### Reference pages

Reference pages document the parts of Relay you program against: the scripting API, the code generator API, MCP tools and file formats. The title is the symbol: `pm.environment`, `add_draft`, `ExportRequest`.

~~~mdx
---
title: pm.environment
description: The variables of the workspace's active environment.
---

## Declaration

```js
pm.environment
```

## Overview

How and when to use it, with a short example.

## Topics

### Reading values

#### get(name)

```js
pm.environment.get(name: string): any
```

Returns the value of the variable named `name`, or `undefined` when there isn't one.

## See Also
~~~

- Functions and tools get `## Parameters` and `## Return Value` sections (or `TypeTable`s) where they apply, then `## Discussion` for behavior that doesn't fit elsewhere.
- Objects list their members under `## Topics`, grouped by H3, with each member as an H4 showing its signature in a code block followed by a one-sentence description.

## Abstracts

The frontmatter `description` is the page's abstract. It's shown under the title, used in Topics and See Also lists and in search.

- One sentence, ending with a period.
- Start with a verb for articles ("Send requests from your scripts and use their responses.") and with a noun phrase for reference pages ("The response to the request that was sent.").
- Don't repeat the title.

## Voice

- Write in second person ("you") and present tense, with confidence. Relay *does* things; it doesn't "will" do them.
- Prefer short sentences and plain words. Contractions are fine.
- Don't write "please", "simply", "just", "easily", "note that" or "in order to".
- Say what Relay does and what you control. Don't describe how it's built: no Swift type names, internal file names or implementation details, except on reference pages whose subject is the format or API itself.
- Name the reason for a behavior only when it helps someone decide what to do.
- Don't promise future features or document behavior you haven't confirmed in the source.

## UI text

- Spell every UI element exactly as Relay shows it, with its capitalization: Edit Workspaces…, Inherit from Parent, Reveal in Finder, Save to Collection. Check each string with `grep` in `Relay/` before you use it.
- Write an ellipsis as the single character …, even where the app's source uses three periods.
- The workspace menu is the menu in the toolbar above the sidebar, labeled with the workspace's name. Call it "the workspace menu".
- UI names are plain text. Don't use bold, italics or code formatting for them. The one exception is a term list, where each item starts with a bold term and a colon (`- **Drafts:** Requests you haven't saved…`).
- Verbs:
  - **choose** a menu item: "Choose File > Import > From Postman…"
  - **click** a button, tab or link: "Click Send."
  - **select** an item in a list, a row or a checkbox: "Select the collection."
  - **turn on** or **turn off** a switch: "Turn on Follow Redirects."
  - **enter** text: "Enter a name."
  - **press** a key: "Press Command-Return."
  - **Control-click** to open a contextual menu.
  - **drag** items.
- Menu paths use `>` with spaces: File > Import > From cURL….
- Name the area of the window before the control: "In the sidebar, click …", "In the request editor, click Headers."
- Settings is "Relay > Settings" and its panes are "the General pane", "the Network pane" and so on.

## Keys

- In prose, spell out modifier names joined by hyphens: Command-Return, Shift-Command-N, Option-Shift-Command-N, Command-Period.
- In tables, use symbols inside `<Kbd>`: `<Kbd>⇧⌘N</Kbd>`.
- Modifier order is Control (⌃), Option (⌥), Shift (⇧), Command (⌘).

## Asides

Use Fumadocs callouts sparingly, at most two on a page:

```mdx
<Callout title="Note">Information that's easy to miss and changes what you'd do.</Callout>
<Callout title="Tip">A faster or better way to do something.</Callout>
<Callout type="warn" title="Important">Something that can lose data or expose credentials.</Callout>
```

## Code

- Use fenced code blocks with a language: `js` for scripts and generators, `sh` for shell, `json` for JSON and `http` for raw requests.
- Every sample should work as written in Relay. Use `https://api.example.com` style hosts.
- Write variables as `{{name}}`.
- Inline code is for literal values you type or read: header names, JSON keys, variable names, file names, API symbols.

## Tables and components

- Use Markdown tables for short reference lists (settings and their defaults, shortcuts).
- Use `<TypeTable>` for object properties and function parameters on reference pages.
- Use `<Tabs>` only when the same task differs by platform or client (for example, Claude Code and Cursor configuration).
- Don't use images. The docs have no screenshots yet.

## Links

- Link between pages with relative file paths without the extension: `[Using variables](../variables/using-variables)`.
- Link the first mention of a concept that has its own page. Don't link the same page twice in a section.

## Files and navigation

- File names are the kebab-case of the title: `managing-environments.mdx`.
- Every section folder has an `index.mdx` and a `meta.json` whose `pages` lists `index` first and then the other pages in reading order.
- When you add a page, add it to its folder's `meta.json` and to the Topics of its `index.mdx`.

## Relay Help

These pages are also Relay's built-in help. After editing them, run `npm install` (once) and `npm run build:help` in `Docs/`, and commit `Relay/Resources/Help/relay-help.json` with your change. `HelpLibraryTests` fails while the help is out of date.

- The build fails on a link or `#hash` that doesn't resolve, so fix what it reports.
- Help's sidebar comes from `meta.json`, with the same order and separators as the site's.
- Help shows the content of `<Tabs>` as one section after another, so make each tab read well on its own.
- A component that isn't listed above needs a case in `renderComponent` in `build-help.mjs`. Without one, the help build fails.
