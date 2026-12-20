// Turn selected guide sections into accessible tabs after Fumadocs assigns
// heading IDs. The source, search index, TOC and Markdown exports stay plain.

const QUICK_START_GROUPS = new Map([
  [
    'get-the-library',
    {
      groupKey: 'build-tool',
      sync: true,
      ariaLabel: 'Choose install method',
      tabs: [
        { headingId: 'install-with-lwpt', value: 'lwpt', label: 'lwpt', icon: 'package' },
        { headingId: 'install-with-plain-fpc', value: 'plain-fpc', label: 'Plain FPC', icon: 'wrench' },
      ],
    },
  ],
  [
    'write-your-own-server',
    {
      groupKey: 'server-style',
      sync: false,
      ariaLabel: 'Choose server code',
      tabs: [
        { headingId: 'schema-builder', value: 'builder', label: 'Schema builder', icon: 'wrench' },
        { headingId: 'annotated-records', value: 'records', label: 'Annotated records', icon: 'file' },
      ],
    },
  ],
  [
    'build',
    {
      groupKey: 'build-tool',
      sync: true,
      ariaLabel: 'Choose build method',
      tabs: [
        { headingId: 'build-with-lwpt', value: 'lwpt', label: 'lwpt', icon: 'package' },
        { headingId: 'build-with-plain-fpc', value: 'plain-fpc', label: 'Plain FPC', icon: 'wrench' },
      ],
    },
  ],
  [
    'register-the-server-with-an-mcp-client',
    {
      groupKey: 'client',
      sync: false,
      ariaLabel: 'Choose MCP client',
      tabs: [
        { headingId: 'claude-code', value: 'claude-code', label: 'Claude Code', icon: 'terminal' },
        { headingId: 'codex', value: 'codex', label: 'Codex', icon: 'code' },
        { headingId: 'grok-bot', value: 'grok-bot', label: 'Grok Bot', icon: 'bot' },
        { headingId: 'antigravity', value: 'antigravity', label: 'Antigravity', icon: 'orbit' },
        { headingId: 't3-code', value: 't3-code', label: 'T3 Code', icon: 'layers' },
      ],
    },
  ],
]);

const SCHEMA_GROUPS = new Map([
  [
    'choose-a-schema-style',
    {
      groupKey: 'schema-style',
      sync: false,
      ariaLabel: 'Choose schema style',
      tabs: [
        { headingId: 'search-with-the-builder', value: 'builder', label: 'Builder', icon: 'wrench' },
        { headingId: 'search-with-a-class', value: 'class', label: 'TMCPArgs', icon: 'layers' },
        { headingId: 'search-with-records', value: 'records', label: 'Annotated records', icon: 'file' },
      ],
    },
  ],
]);

function isHeading(node, tagName) {
  return node?.type === 'element' && node.tagName === tagName;
}

function headingId(node) {
  const id = node?.properties?.id;
  return typeof id === 'string' ? id : undefined;
}

export function rehypeGuideTabs() {
  return (tree, file) => {
    const path = String(file?.path ?? file?.history?.[0] ?? '').replace(/\\/g, '/');
    const guide = path.match(/(?:^|\/)docs\/guides\/(quick-start|schemas)\.md$/);
    if (!guide) return;
    const groups = guide[1] === 'quick-start' ? QUICK_START_GROUPS : SCHEMA_GROUPS;
    const children = tree.children;
    if (!Array.isArray(children)) return;

    const matchedSections = new Set();
    const anchors = {};
    const defaults = {};
    const output = [];
    let i = 0;

    while (i < children.length) {
      const node = children[i];
      if (!isHeading(node, 'h2')) {
        output.push(node);
        i += 1;
        continue;
      }

      const sectionId = headingId(node);
      const spec = sectionId ? groups.get(sectionId) : undefined;
      if (!spec) {
        output.push(node);
        i += 1;
        continue;
      }

      matchedSections.add(sectionId);
      output.push(node);
      i += 1;

      // Collect everything inside this H2 section until the next H2 or EOF.
      const sectionNodes = [];
      while (i < children.length && !isHeading(children[i], 'h2')) {
        sectionNodes.push(children[i]);
        i += 1;
      }

      const firstH3 = sectionNodes.findIndex((n) => isHeading(n, 'h3'));
      if (firstH3 < 0) {
        throw new Error(
          `rehypeGuideTabs: section "#${sectionId}" in ${path} has no H3 choice headings`,
        );
      }

      // Preserve intro prose/commands before the first choice heading.
      for (const intro of sectionNodes.slice(0, firstH3)) {
        output.push(intro);
      }

      // Split the remainder into H3 panels.
      const panels = [];
      for (let j = firstH3; j < sectionNodes.length; j += 1) {
        const entry = sectionNodes[j];
        if (isHeading(entry, 'h3')) {
          panels.push({ heading: entry, nodes: [entry] });
        } else if (panels.length > 0) {
          panels[panels.length - 1].nodes.push(entry);
        }
      }

      const actualIds = panels.map((panel) => headingId(panel.heading));
      const expectedIds = spec.tabs.map((tab) => tab.headingId);
      if (
        actualIds.length !== expectedIds.length ||
        actualIds.some((id, idx) => id !== expectedIds[idx])
      ) {
        throw new Error(
          `rehypeGuideTabs: section "#${sectionId}" expected H3 headings [${expectedIds.join(', ')}], ` +
            `found [${actualIds.join(', ')}]`,
        );
      }

      if (!(spec.groupKey in defaults) && spec.tabs[0]) {
        defaults[spec.groupKey] = spec.tabs[0].value;
      }

      const tabElements = panels.map((panel, idx) => {
        const tab = spec.tabs[idx];
        anchors[tab.headingId] = { groupKey: spec.groupKey, value: tab.value };
        panel.heading.properties = {
          ...(panel.heading.properties ?? {}),
          dataChoiceTabHeading: 'true',
        };
        return {
          type: 'mdxJsxFlowElement',
          name: 'ChoiceTab',
          attributes: [
            { type: 'mdxJsxAttribute', name: 'groupKey', value: spec.groupKey },
            { type: 'mdxJsxAttribute', name: 'value', value: tab.value },
            { type: 'mdxJsxAttribute', name: 'anchorId', value: tab.headingId },
          ],
          children: panel.nodes,
        };
      });

      const itemsMeta = spec.tabs.map(({ value, label, icon, headingId: anchorId }) => ({
        value,
        label,
        icon,
        anchorId,
      }));

      output.push({
        type: 'mdxJsxFlowElement',
        name: 'ChoiceTabs',
        attributes: [
          { type: 'mdxJsxAttribute', name: 'groupKey', value: spec.groupKey },
          { type: 'mdxJsxAttribute', name: 'sync', value: spec.sync ? 'true' : 'false' },
          { type: 'mdxJsxAttribute', name: 'ariaLabel', value: spec.ariaLabel },
          { type: 'mdxJsxAttribute', name: 'items', value: JSON.stringify(itemsMeta) },
        ],
        children: tabElements,
      });
    }

    for (const expectedSection of groups.keys()) {
      if (!matchedSections.has(expectedSection)) {
        throw new Error(
          `rehypeGuideTabs: missing section "#${expectedSection}" in ${path}`,
        );
      }
    }

    tree.children = [
      {
        type: 'mdxJsxFlowElement',
        name: 'ChoiceTabsProvider',
        attributes: [
          { type: 'mdxJsxAttribute', name: 'anchors', value: JSON.stringify(anchors) },
          { type: 'mdxJsxAttribute', name: 'defaults', value: JSON.stringify(defaults) },
        ],
        children: output,
      },
    ];
  };
}
