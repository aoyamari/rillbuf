#!/usr/bin/env node
// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Dev-only generator. Writes bridge/library/rillbuf.json: the official openuiLibrary from
// @openuidev/react-ui (MIT, github.com/thesysdev/openui), narrowed with `extend({ components:
// { remove } })` to the components rillbuf renders. `remove` also drops the names from every
// parent union and component group, so models only see what rillbuf can draw, under the
// standard names and prop orders.
//
//   make library        (installs this folder's pinned deps, then runs this script)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { openuiLibrary } from "@openuidev/react-ui/genui-lib";

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.resolve(here, "../../bridge/library/rillbuf.json");

/** The components rillbuf renders, by openuiLibrary group. */
export const RILLBUF_COMPONENTS = [
  // Layout
  "Stack", "Tabs", "TabItem", "Accordion", "AccordionItem", "Steps", "StepsItem", "Separator",
  // Content
  "Card", "CardHeader", "TextContent", "MarkDownRenderer", "Callout", "TextCallout", "CodeBlock",
  "InlineHeader",
  // Tables
  "Table", "Col",
  // Charts
  "BarChart", "LineChart", "HorizontalBarChart", "Series", "PieChart",
  // Forms
  "Form", "FormControl", "Label", "Input", "TextArea", "Select", "SelectItem", "CheckBoxGroup",
  "CheckBoxItem", "RadioGroup", "RadioItem", "SwitchGroup", "SwitchItem",
  // Buttons
  "Button", "Buttons",
  // Data display (Icon stays because Tag.icon refers to it)
  "Tag", "TagBlock", "ListBlock", "ListItem", "Icon",
];

const keep = new Set(RILLBUF_COMPONENTS);
const missing = RILLBUF_COMPONENTS.filter((n) => !(n in openuiLibrary.components));
if (missing.length) throw new Error(`not in openuiLibrary: ${missing.join(", ")}`);
const remove = Object.keys(openuiLibrary.components).filter((n) => !keep.has(n));
const library = openuiLibrary.extend({ components: { remove } });

const spec = { id: "rillbuf", ...library.toSpec() };
fs.writeFileSync(out, JSON.stringify(spec, null, 2) + "\n");
console.error(
  `wrote ${path.relative(process.cwd(), out)}: ${Object.keys(spec.components).length} components, root ${spec.root}`,
);
