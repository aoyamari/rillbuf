// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Turn the runtime's evaluated tree into the wire form of protocol v1 (docs/protocol.md):
//
//   node     {"$component": "Card", "key": "root/kpis", "id": "kpis", "partial": false,
//             "props": {...}, "field"?: {"name", "form", "binding", "value", "error"?}}
//   action   {"$action": [{"action": "OpenUrl", "args": ["https://..."]}]}
//   binding  {"$binding": "$query", "value": "current value"}
//
// Props that are null or absent are left out; array elements are kept as they are, nulls
// included. Actions use the summary of the conformance fixtures (spec/fixtures/1.0/README.md),
// so the wire tree is the canonical tree plus rendering data (key, id, partial, field, value).
import {
  builtInValidators,
  evaluate,
  isElementNode,
  isReactiveAssign,
  parseRules,
  parseStructuredRules,
  resolveStateField,
  validate,
} from "@openuidev/lang-core";

/** What is wrong with `value` under a field's `rules` prop (object or string list), or null. */
export function fieldError(value, rules) {
  if (rules == null) return null;
  const parsed = (Array.isArray(rules) ? parseRules(rules) : parseStructuredRules(rules)).filter(
    (r) => r.type in builtInValidators,
  );
  return (parsed.length && validate(value, parsed)) || null;
}

/** The component that scopes form fields, as in react-lang and the reference test renderers. */
const FORM = "Form";

/**
 * @param {object | null} root the evaluated root ElementNode
 * @param {{ view: object, fields: Map<string, {valueProp: string|null}>,
 *           actionParams: Record<string, string[]> }} ctx
 * @returns {{ root: object | null, index: Map<string, {node: object, formName?: string}> }}
 *   `index` maps every node key to its evaluated node and enclosing form, for actions and input.
 */
export function toWire(root, ctx) {
  const index = new Map();
  const { view } = ctx;
  const evalAst = (ast) => {
    try {
      return evaluate(ast, view.evaluationContext);
    } catch {
      return null;
    }
  };

  function summarizeStep(s) {
    switch (s.type) {
      case "continue_conversation":
        return { action: "ToAssistant", args: s.context == null ? [s.message] : [s.message, plain(s.context)] };
      case "open_url":
        return { action: "OpenUrl", args: [s.url] };
      case "set":
        return { action: "Set", args: [s.target, plain(evalAst(s.valueAST) ?? null)] };
      case "reset":
        return { action: "Reset", args: s.targets };
      case "run":
        return { action: "Run", args: [s.statementId] };
      default: {
        const params = s.params ?? {};
        const keys = ctx.actionParams[s.name] ?? Object.keys(params);
        return { action: s.name, args: keys.map((k) => plain(params[k])) };
      }
    }
  }

  /** A value with no element nodes in it (action context, custom action params). */
  function plain(v) {
    return value(v, null, null, undefined);
  }

  function value(v, parentKey, seen, formName) {
    if (v === undefined || v === null) return null;
    if (typeof v !== "object") return v;
    if (Array.isArray(v)) return v.map((x) => value(x, parentKey, seen, formName));
    if (isElementNode(v)) return node(v, parentKey, seen, formName);
    if (Array.isArray(v.steps)) return { $action: v.steps.map(summarizeStep) };
    if (isReactiveAssign(v)) return { $binding: v.target, value: plain(view.store.get(v.target)) };
    return Object.fromEntries(
      Object.entries(v).map(([k, x]) => [k, value(x, parentKey, seen, formName)]),
    );
  }

  /** `parent/id`, with `#2`, `#3`, ... for the next nodes with the same id under one parent. */
  function keyOf(n, parentKey, seen) {
    const id = n.componentId ?? n.statementId ?? n.typeName;
    if (!parentKey) return id;
    const count = (seen.get(id) ?? 0) + 1;
    seen.set(id, count);
    return `${parentKey}/${id}${count > 1 ? `#${count}` : ""}`;
  }

  function node(n, parentKey, seen, formName) {
    const key = keyOf(n, parentKey, seen);
    const childSeen = new Map();
    const childForm =
      n.typeName === FORM && typeof n.props.name === "string" ? n.props.name : formName;
    const props = {};
    for (const [k, v] of Object.entries(n.props)) {
      const w = value(v, key, childSeen, childForm);
      if (w !== null) props[k] = w;
    }
    const out = {
      $component: n.typeName,
      key,
      id: n.componentId ?? n.statementId ?? null,
      partial: !!n.partial,
      props,
    };
    const fieldSpec = ctx.fields.get(n.typeName);
    if (fieldSpec && typeof n.props.name === "string") out.field = field(n, fieldSpec, formName);
    index.set(key, { node: n, formName });
    return out;
  }

  function field(n, { valueProp }, formName) {
    const bound = valueProp ? n.props[valueProp] : undefined;
    const f = resolveStateField(
      n.props.name,
      bound,
      view.store,
      view.evaluationContext,
      (name) => view.getFieldValue(formName, name),
      () => {},
    );
    const out = {
      name: n.props.name,
      form: formName ?? null,
      binding: isReactiveAssign(bound) ? bound.target : null,
      value: plain(f.value),
    };
    // lang-core's validators, as react-lang runs them; Emacs shows the message once the
    // reader has set the field or tried to send the form.
    const error = fieldError(f.value, n.props.rules);
    if (error) out.error = error;
    return out;
  }

  return { root: root ? node(root, null, null, undefined) : null, index };
}

/**
 * The canonical summary of the conformance fixtures from a wire value: `{type, props}` for
 * components, `{actions}` for actions, `{$binding}` for bindings.
 */
export function canonical(w) {
  if (w === null || typeof w !== "object") return w;
  if (Array.isArray(w)) return w.map(canonical);
  if ("$component" in w) {
    return {
      type: w.$component,
      props: Object.fromEntries(Object.entries(w.props).map(([k, v]) => [k, canonical(v)])),
    };
  }
  if ("$action" in w) return { actions: w.$action };
  if ("$binding" in w) return { $binding: w.$binding };
  return Object.fromEntries(Object.entries(w).map(([k, v]) => [k, canonical(v)]));
}
