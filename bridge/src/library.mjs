// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Load a LibrarySpec JSON (prompt.md, section 2) as a runtime Library.
//
// Parsing reads the spec's JSON Schema as it is (`toJSONSchema`). Evaluation only needs each
// component's prop keys, with the reactive mark on bindable props (signature `$binding<`), so
// props are `z.any()`. This is how the reference conformance runners build the test library.
import fs from "node:fs";
import * as z from "zod/v4";
import { createLibrary, defineAction, defineComponent, markReactive } from "@openuidev/lang-core";

/** Props whose signature prints `$binding<...>`: `Input(name: string, value?: $binding<string>)`. */
function bindableProps(signature) {
  return new Set([...signature.matchAll(/(\w+)\??: \$binding</g)].map((m) => m[1]));
}

function propsSchema(properties, bindable = new Set()) {
  const shape = Object.keys(properties ?? {}).map((key) => {
    const s = z.any();
    if (bindable.has(key)) markReactive(s);
    return [key, s];
  });
  return z.object(Object.fromEntries(shape));
}

/**
 * @param {string | object} specOrPath a LibrarySpec object or the path of its JSON file
 * @param {{ functions?: Record<string, (args: object) => unknown> }} [options]
 *   implementations of the spec's custom functions (`@Name(...)`), keyed by name
 * @returns {{ spec: object, library: object, fields: Map<string, {valueProp: string|null}>,
 *            actionParams: Record<string, string[]> }}
 */
export function loadLibrary(specOrPath, { functions = {} } = {}) {
  const spec =
    typeof specOrPath === "string" ? JSON.parse(fs.readFileSync(specOrPath, "utf8")) : specOrPath;
  const { schema } = spec;

  // Field components: a `name` prop plus a bindable prop holding the value (Input, Select, ...).
  const fields = new Map();
  const components = Object.entries(spec.components).map(([name, { signature, description }]) => {
    const properties = schema.$defs?.[name]?.properties ?? {};
    const bindable = bindableProps(signature);
    if ("name" in properties && bindable.size > 0) {
      fields.set(name, { valueProp: bindable.has("value") ? "value" : [...bindable][0] });
    }
    return defineComponent({
      name,
      description: description ?? "",
      props: propsSchema(properties, bindable),
      component: null,
    });
  });

  const actions = Object.entries(schema.actions ?? {}).map(([name, a]) =>
    defineAction({ name, description: a.description ?? "", params: propsSchema(a.params?.properties) }),
  );
  const actionParams = Object.fromEntries(
    Object.entries(schema.actions ?? {}).map(([name, a]) => [
      name,
      Object.keys(a.params?.properties ?? {}),
    ]),
  );

  const base = createLibrary({ components, actions, root: spec.root });
  const library = {
    ...base,
    // The runtime only reads `fn` from each function; the schema entry comes from toJSONSchema.
    functions: Object.fromEntries(
      Object.keys(schema.functions ?? {})
        .filter((name) => typeof functions[name] === "function")
        .map((name) => [name, { name, fn: functions[name] }]),
    ),
    toJSONSchema: () => schema,
  };
  return { spec, library, fields, actionParams };
}
