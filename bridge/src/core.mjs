// rillbuf: an OpenUI Lang renderer for Emacs.
//
// The bridge's pinned @openuidev/lang-core, re-exported for tests and tools outside bridge/,
// so they share one module instance with the bridge (reactive marks live in a registry).
export * from "@openuidev/lang-core";
