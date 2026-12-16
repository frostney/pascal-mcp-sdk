# Skills

Use `MCP.Skills` to publish [Agent Skills](https://agentskills.io/specification)
as `skill://` resources. Each skill contains a `SKILL.md` file and optional
supporting files. Hosts can verify each file against its listed SHA-256
digest and byte size. The SDK implements the
[beta Skills extension](https://github.com/modelcontextprotocol/ext-skills/blob/ba23984ab9859c88663d1ce1d93fa81942cae5a2/specification/beta/skills.mdx)
(`io.modelcontextprotocol/skills`).

## Register a skill

```pascal
uses fpjson, MCP.Server, MCP.Skills;

RegisterSkill(Server, 'git-workflow',
  TJSONObject.Create(['name', 'git-workflow',
    'description', 'Follow this team''s Git conventions for branches ' +
    'and commits']),
  '# Git workflow' + LineEnding + LineEnding +
  'Branch from main. Commit messages follow ' +
  '[the conventions](references/commits.md).' + LineEnding,
  [MCPSkillFile('references/commits.md', CommitsText),
   MCPSkillFile('assets/flow.png', FlowPng)]);
```

- **Path.** Use letters, digits, `-`, `.`, `_` and `~` in slash-separated
  segments. The last segment must equal the frontmatter `name`. For
  `acme/billing/refunds` the name is `refunds`.
- **Frontmatter.** Use 1–64 lowercase ASCII letters, digits or single
  internal hyphens for `name` and 1–1024 characters for `description`.
  The SDK checks `compatibility`, `license`, `allowed-tools` and `metadata`
  and preserves other fields.
- **Body.** Supply the text after the frontmatter. The SDK writes
  `SKILL.md` from the same data it lists. Use strings for fractional numbers.
- **Files.** Pass relative paths, raw bytes and optional media types.
  The SDK infers a missing type from the extension, falling back to
  `text/plain` for UTF-8 or `application/octet-stream` otherwise. It serves
  UTF-8 as text and other bytes as base64. Digests cover the raw bytes.

Each skill can contain up to 512 files and 16 MiB, including `SKILL.md`
and nested skills. Invalid fields or paths, duplicate or occupied URIs,
a file under another file and exceeded limits raise `EMCPServer` without
changing the registry. Registering a separate resource under `skill://`
fails at startup.

## Load a skills directory

```pascal
RegisterSkillDirectory(Server, 'skills', 'acme');
```

Here `skills/billing/refunds/SKILL.md` becomes
`skill://acme/billing/refunds/SKILL.md`. Omit `'acme'` to use the path
relative to the root. Each directory below the root containing `SKILL.md`
defines a skill. Files keep their original bytes. Empty directories
appear in directory reads. Dot-prefixed names and files outside skills
are omitted.

**Load only a trusted, stable tree.** The SDK checks entries before
reopening them by name. It rejects symlinks (including the root),
unreadable directories and special files. It checks listed sizes before
reading files, including limits on previously registered parent skills.
A failure leaves the whole new tree unregistered.

### Frontmatter on disk

Use the YAML subset that YAML 1.1 and 1.2 parsers read consistently.

- Block mappings and lists, plain strings (including multiline),
  single-line quoted strings and `|` or `>` blocks with optional `-` or `+`.
- Lowercase `true`, `false`, `null` and whole numbers.
- Quote ambiguous values such as `yes`, `on`, `1.0`, `012` and dates.
  Also quote strings starting with a digit, sign or dot (even `"3d-printing"`),
  or containing a colon followed by a space or a space followed by `#`.
- Avoid flow collections (`[a, b]`), anchors and tags. Escape tabs,
  control characters, U+2028 and U+2029 inside double quotes
  (`\t`, `\u2028`, `\u2029`).

Syntax errors raise `EMCPServer` with the file and line. Registration
errors identify the skill.

## What the server serves

The first `RegisterSkill` advertises resources and the extension.

| Method | Result |
| --- | --- |
| `skills/list` | Frontmatter and each file's `uri`, `digest` and `size`. `PageSize` never splits an entry. |
| `skills/get` | One entry by `SKILL.md` URI. Other URIs return `-32602`. |
| `resources/read` | One file. Skill files stay out of `resources/list`. |
| `resources/directory/read` | Direct children, with `inode/directory` for folders. A non-directory URI returns `-32602`. |

A nested skill gets its own entry. Its files also count in the parent
listing. Classic clients receive the same answers without `2026-07-28`
result fields. Point the model to a skill by putting its URI in
`Server.Instructions`, for example `skill://git-workflow/SKILL.md`.

## Settings

By default the SDK advertises `directoryRead`. Call
`DeclareExtension(MCP_SKILLS_EXTENSION, Settings)` first to supply your
own settings. Directory reads work either way. See the
[server API](../reference/server.md#extensions) for the extension hooks.
