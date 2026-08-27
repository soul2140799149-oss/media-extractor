import Foundation

enum XHSStateSerializationScript {
    static let source = #"""
    (() => {
      const root = window.__INITIAL_STATE__;
      if (typeof root === 'undefined' || root === null) return null;
      const seen = new WeakSet();
      const normalize = (value) => {
        if (typeof value === 'undefined') return null;
        if (typeof value === 'bigint') return value.toString(10);
        if (typeof value === 'number' || typeof value === 'string' || typeof value === 'boolean' || value === null) return value;
        if (typeof value === 'function' || typeof value === 'symbol') return null;
        if (value instanceof Date) return value.toISOString();
        if (value instanceof Map) {
          const object = {};
          for (const [key, child] of value.entries()) object[String(key)] = normalize(child);
          return object;
        }
        if (value instanceof Set) return Array.from(value.values(), normalize);
        if (typeof value === 'object') {
          if (seen.has(value)) return null;
          seen.add(value);
          if (Array.isArray(value)) return value.map(normalize);
          const object = {};
          for (const key of Object.keys(value)) object[key] = normalize(value[key]);
          return object;
        }
        return null;
      };
      return JSON.stringify(normalize(root));
    })()
    """#
}
